-- Shared Lua API. The host supplies _rpc, _exec, _prompt and the JSON codec.
local actions, bindings, handlers, modeOrder = {}, {}, {}, {}
local steps, registered, handles = {}, {}, {}
local meta = { actions={}, bindings={}, modes={}, hosts={}, declared_hosts={}, settings={} }
-- Only functions behind registered keys may change during dispatch. The
-- keymap, action catalog and event subscriptions describe the loaded file.
local function loadOnly(name)
  if not _loading() then error("rex."..name..": only available while the file loads",3) end
end
local function record(op)
  table.insert(steps,op)
  return op
end
function _keys() return {steps=steps,actions=registered} end
local ctx, queue = {}, {}
rex = { json={encode=_encode,decode=_decode}, ui={}, layout={}, args={} }
saurus = rex
function io.popen() error("io.popen is unavailable, use rex.exec instead",2) end
function os.execute() error("os.execute is unavailable, use rex.exec instead",2) end
function _context(c, args, contextOnly)
  ctx, queue = c, {}
  -- Configured actions called from the CLI receive their inputs through
  -- run(ctx,args). Script globals belong to the script that called them.
  if contextOnly then
    rex.session_id, rex.block_id, rex.client_id, rex.args = nil,nil,nil,nil
    return
  end
  rex.session_id, rex.block_id, rex.client_id, rex.args = c.session_id, c.block_id, c.client_id, args or {}
end
local function source(full)
  local info=debug.getinfo(3,"Sl")
  if not info then return "init.lua" end
  local file=(info.source or "init.lua"):gsub("^@","")
  return (full and file or file:match("[^/]+$"))..":"..tostring(info.currentline)
end
local plugins = {}
function _plugins() return plugins end
function rex.plugin(p)
  assert(type(p)=="table","rex.plugin requires a table")
  if _script_log then return end
  table.insert(plugins,{name=p.name,program=p.program,args=p.args,env=p.env,settings=p.settings,disabled=p.disabled,source=source()})
end
function rex.set(k,v)
  loadOnly("set")
  assert(type(k)=='string' and k~='', 'expected a setting name')
  local at = source()
  if _script_log then return end
  _setting(k,v,at)
end
-- Shorthand and full JSON schemas share one representation in config check,
-- client.keymap and the CLI. The schema guides KEY=VALUE parsing at the caller.
local argumentTypes={string=true,number=true,integer=true,boolean=true,array=true,object=true,any=true}
local function argumentSchema(args)
  if type(args)~="table" then
    return nil,('field "args" must be a table, got %s'):format(type(args))
  end
  if args.type~=nil then return args end
  local names,required={},{}
  for k in pairs(args) do
    if type(k)~="string" then
      return nil,('field "args": shorthand names must be strings, got %s'):format(type(k))
    end
    table.insert(names,k)
  end
  table.sort(names)
  local schema={type="object",properties={},additionalProperties=false}
  for _,k in ipairs(names) do
    local value=args[k]
    if type(value)~="string" then
      return nil,('field "args": shorthand type for %q must be a string, got %s'):format(k,type(value))
    end
    local kind=value:gsub("%?$","")
    if not argumentTypes[kind] then
      return nil,('field "args": unknown shorthand type %q for %q'):format(value,k)
    end
    schema.properties[k]=kind=="any" and {} or {type=kind}
    if kind==value then table.insert(required,k) end
  end
  if #required>0 then schema.required=required end
  return schema
end
local actionOrigins = {}
function rex.action(a)
  loadOnly("action")
  local at = source()
  local function problem(msg) _diagnostic("error",at,"rex.action: "..msg) end
  if type(a)~="table" then return problem("expected a table, got "..type(a)) end
  for _,field in ipairs({"name","title","run"}) do
    local want = field=="run" and "function" or "string"
    if a[field]==nil or a[field]=="" then
      return problem(('field %q is required'):format(field))
    end
    if type(a[field])~=want then
      return problem(('field %q must be a %s, got %s'):format(field,want,type(a[field])))
    end
  end
  if a.name:find(".",1,true) then
    return problem(('action name %q: a dotted name belongs to a client or a block type'):format(a.name))
  end
  if not a.name:match("^[a-z0-9_]+$") then
    return problem(('action name %q must match [a-z0-9_]+'):format(a.name))
  end
  local schema,err
  if a.args~=nil then
    schema,err=argumentSchema(a.args)
    if err then return problem(err) end
  end
  local old = actionOrigins[a.name]
  if old then
    _diagnostic("warning",at,('action %q is already defined at %s, so this definition replaces it'):format(a.name,old.file))
    old.row.source=at
  else
    local row={name=a.name,source=at}
    table.insert(registered,row)
    actionOrigins[a.name]={row=row}
  end
  actionOrigins[a.name].file=source(true)
  actions[a.name]=a.run
  meta.actions[a.name]={title=a.title, category=a.category or "Actions", description=a.description, keywords=a.keywords, args=schema,repeats=a.repeats}
end
local function declareMode(name,opts,at)
  assert(name~="root" and name:match("^[a-z0-9_-]+$"),"invalid mode name")
  if not meta.modes[name] then table.insert(modeOrder,name) end
  meta.modes[name]={name=name,exclusive=opts and opts.exclusive or false,source=at}
end
function rex.mode(name,opts)
  loadOnly("mode")
  declareMode(name,opts,source())
  record{op="mode",mode=name,exclusive=opts and opts.exclusive or false,source=source()}
end
local function path(b) return b.mode and b.mode.."/"..b.key or b.key end
local function refreshBinding(key)
  local action="__key_"..key
  actions[action]=nil
  for i=#bindings,1,-1 do
    local b=bindings[i]
    if path(b)==key then
      if b.fn then
        actions[action]=function(c,ev)
          ev.keybinding=ev.keybinding or key:match("[^>]+$")
          return _dispatch_key(key,ev).handled
        end
      end
      meta.bindings[key]={key=key,action=b.action or action,args=b.args,source=b.source}
      return
    end
  end
  meta.bindings[key]={action="",key=key}
end
function rex.bind(key, action, args)
  assert(type(key)=="string" and key~="","expected a key")
  if type(action)~="function" then loadOnly("bind") end
  local mode,suffix=key:match("^([%w_-]+)/(.+)$")
  local at=source()
  local normalized,keys=_normalize_keys(suffix or key)
  if not normalized then
    if _loading() then _diagnostic("error",at,keys) end
    return
  end
  local b={key=normalized,mode=mode,args=args,source=at}
  key=path(b)
  if type(action)=="function" then
    if mode then
      if not _loading() then error("rex.bind: a mode requires a named action",2) end
      _diagnostic("error",at,('rex.bind: %q binds a function, but a binding in a mode can only bind an action by name, so define one with rex.action and bind that'):format(key),mode)
      return
    end
    b.fn=action
  else
    assert(type(action)=="string" and action~="","expected action name or function")
    b.action=action
  end
  if mode and not meta.modes[mode] then declareMode(mode,nil,at) end
  table.insert(bindings,b)
  if not _loading() then return end
  handles[b]=record{op="bind",key=b.key,keys=keys,handler=b.fn and true or nil,mode=mode,action=b.action or "client.key.forward",source=at,args=b.args}
  refreshBinding(key)
end
function rex.unbind(key,target)
  local one=type(key)=="table" and key.key and key
  local mode=type(key)=="table" and not one and key.mode
  local changing=not _loading()
  if one or mode then loadOnly("unbind") end
  if mode then record{op="remove",mode=mode,source=source()}
  elseif not one then
    local group,suffix=key:match("^([%w_-]+)/(.+)$")
    local normalized,keys=_normalize_keys(suffix or key)
    if not normalized then
      if not changing then _diagnostic("error",source(),keys) end
      return 0
    end
    key=group and group.."/"..normalized or normalized
    if not changing and type(target)~="function" then
      record{op="remove",key=normalized,keys=keys,mode=group,action=target,source=source()}
    end
  end
  local n=0
  for i=#bindings,1,-1 do
    local b=bindings[i]
    local matches=not one and not mode and path(b)==key and
      (target==nil or target==b.fn or target==b.action)
    if (mode and b.mode==mode) or one==b or (matches and (not changing or b.fn)) then
      if not changing and (one or type(target)=="function") and handles[b] then handles[b].op="skip" end
      handles[b]=nil
      table.remove(bindings,i)
      n=n+1
    end
  end
  if changing then return n end
  if mode then
    for k in pairs(meta.bindings) do if k:sub(1,#mode+1)==mode.."/" then meta.bindings[k]=nil end end
    meta.modes[mode]=nil
    for i,v in ipairs(modeOrder) do if v==mode then table.remove(modeOrder,i);break end end
  elseif one then refreshBinding(path(one))
  elseif n>0 or not target or not meta.bindings[key] then
    refreshBinding(key)
    if n==0 and type(target)=="string" then meta.bindings[key].target=target end
  end
  return n
end
function _dispatch_key(name,ev)
  local prefix=ev.prefix and table.concat(ev.prefix,">")..">" or ""
  local logical=ev.keybinding and prefix..ev.keybinding
  local physical=ev.physical_keybinding and prefix..ev.physical_keybinding
  -- A handler can replace or remove any of these bindings. Changes affect
  -- the next key, not the remaining callbacks for this press.
  local callbacks={}
  for i=#bindings,1,-1 do
    local item=bindings[i]
    if item.fn and (item.key==logical or item.key==physical or item.key==name) then
      table.insert(callbacks,item.fn)
    end
  end
  for _,fn in ipairs(callbacks) do
    if fn(ctx,ev) then return {handled=true,queue=queue} end
  end
  return {handled=false,queue=queue}
end
function rex.bindings(filter)
  loadOnly("bindings")
  local result={}
  local key
  if filter and filter.key then
    local problem
    key,problem=_normalize_keys(filter.key)
    if not key then _diagnostic("error",source(),"rex.bindings: "..problem);return result end
  end
  for _,b in ipairs(bindings) do
    local valid=not key or b.key==key
    for name,v in pairs(filter or {}) do if name~="key" and b[name]~=v then valid=false end end
    if valid then table.insert(result,b) end
  end
  return result
end
function rex.modes()
  loadOnly("modes")
  local t={}
  for _,name in ipairs(modeOrder) do table.insert(t,meta.modes[name]) end
  return t
end
local depth=0
function _save_context()
  local c,q,n,a=ctx,queue,depth,rex.args
  depth=0
  _context({})
  return function()
    _context(c,a,a==nil)
    queue,depth=q,n
  end
end
function _has_action(name) return actions[name]~=nil end
local function invoke(name,args,outer)
  if not actions[name] then return nil,"unknown action "..name end
  if depth>=16 then return nil,"action nesting limit" end
  args=args or {}
  depth=depth+1
  local ok,value,err=true,nil,nil
  if outer then value,err=actions[name](ctx,args)
  else ok,value,err=pcall(actions[name],ctx,args) end
  depth=depth-1
  if not ok then return nil,value end
  return value,err
end
function rex.invoke(name,args) return invoke(name,args,false) end
function _perform(name,args)
  depth=0
  local result,err=invoke(name,args,true)
  if result==nil and err and rex.args~=nil then error(err,0) end
  return {result=result,queue=queue}
end
function _script_action(name,args)
  return (invoke(name,args,true))
end
function _metadata() return meta end
function rex.call(method,args) return _rpc(method,args or {},ctx.server) end
local function methods(prefix,default,server)
  return setmetatable({}, {__index=function(_,key)
    return function(a)
      a=a or {}
      if not server and default and not a[default] then a[default]=ctx[default] end
      return _rpc(prefix.."."..key,a,server or (prefix=="session" and ctx.server or nil))
    end
  end})
end
rex.session=methods("session","session_id")
rex.client=methods("client","client_id")
function rex.client.queue(name,args)
  if _key_handler() then error("rex.client.queue: a key handler cannot queue client actions",2) end
  assert(ctx.client_id,"no client")
  table.insert(queue,{action=name,args=args or {}})
end
local function blocks(server)
  local block={}
  function block.call(creator,method,a)
    a=a or {}
    local sid=a.session_id or (not server and ctx.session_id or nil)
    local bid=a.block_id or (not server and ctx.block_id or nil)
    local args={}
    for k,v in pairs(a) do if k~="session_id" and k~="block_id" then args[k]=v end end
    return _rpc("block.method",{session_id=sid,block_id=bid,method=method,creator_name=creator,args=args},server or ctx.server)
  end
  return setmetatable(block,{__call=function(_,target,creator)
    local label=server or ctx.server
    local sid=not server and ctx.session_id or nil
    local bid=target or (not server and ctx.block_id or nil)
    if _script_notice and not bid then
      error('rex.block: there is no current block, so pass a block ID or label, such as rex.block("tests")',3)
    end
    local b,err=_rpc("session.describe_block",{block_id=bid,session_id=not target and sid or nil},label)
    if not b then return nil,err end
    local handle={id=b.block.block_id,session_id=b.session_id or sid,_handle=true}
    function handle:close() return _rpc("block.close",{block_id=self.id,session_id=rawget(self,"session_id")},label) end
    function handle:event(ev) return _rpc("block.event",{block_id=self.id,session_id=rawget(self,"session_id"),event=ev},label) end
    function handle:call(method,a)
      local args={}
      for k,v in pairs(a or {}) do args[k]=v end
      args.block_id=self.id;args.session_id=rawget(self,"session_id")
      return block.call(creator or b.block.creator_name,method,args)
    end
    return setmetatable(handle,{__index=function(_,k)return function(self,a)return self:call(k,a) end end})
  end})
end
rex.block=blocks()
function rex.layout.block(spec) return {block=spec} end
for _,direction in ipairs({"horizontal","vertical"}) do
  rex.layout[direction]=function(r,a,b)return {split={direction=direction,ratio=r,before=a,after=b}} end
end
function rex.host(h)
  loadOnly("host")
  if type(h) ~= "table" then h={} end
  local addresses=h.endpoints
  if h.endpoint and not addresses then addresses={h.endpoint} end
  table.insert(meta.declared_hosts, {label=h.label, endpoints=addresses, id=h.id,
    icon=h.icon, source=source()})
end
function rex.servers() return _servers() end
function rex.server(label)
  for _,name in ipairs(_servers()) do
    if label==name then
      return {session=methods("session",nil,name),block=blocks(name),
        call=function(method,args) return _rpc(method,args or {},name) end}
    end
  end
  error("unknown server "..tostring(label),2)
end
function rex.ui.input(opts) return _prompt("input",opts) end
function rex.ui.pick(opts) return _prompt("pick",opts) end
function rex.on(name,fn)
  loadOnly("on")
  if name=="terminal.process_changed" or name=="com.superlogical.terminal.process_changed" or name=="block_event" then meta.process_events=true end
  if name=="terminal.ports_changed" or name=="com.superlogical.terminal.ports_changed" or name=="block_event" then meta.port_events=true end
  handlers[name]=handlers[name] or {};table.insert(handlers[name],fn)
end
function _subscriptions()
  local names={}
  for name in pairs(handlers) do names[name]=true end
  return names
end
-- The public event has flattened fields as well as a distinct payload.
-- A single terminal event has three subscription names.
function _event(name,fields)
  local payload,ev={},{}
  for k,v in pairs(fields) do ev[k],payload[k]=v,v end
  if name=="session_created" then
    ev.session={session_id=fields.session_id,label=fields.label}
    payload={session=ev.session}
  end
  if name=="block_event" then
    if type(ev.payload)=="table" then
      for k,v in pairs(ev.payload) do if ev[k]==nil then ev[k]=v end end
    end
    ev.source="session"
    ev.type="block_event"
    return ev
  end
  local creator,kind=name:match("^([^.]+)%.(.+)$")
  if creator then
    ev.creator_name=fields.creator_name or "com.superlogical."..creator
    ev.name=kind
    ev.type="block_event"
    ev.source="session"
    payload.session_id,payload.block_id,payload.creator_name=nil,nil,nil
  else
    ev.type=name
    if fields.session_id and name~="session_created" and name~="session_destroyed" and name~="session_moved" then
      ev.source="session"
      payload.session_id=nil
    else ev.source="server" end
  end
  ev.payload=payload
  return ev
end
function _matches_event(name,ev,filter)
  return filter==name or filter==ev.type or
    (ev.type=="block_event" and filter==ev.creator_name.."."..ev.name)
end
function _emit(name,ev,context,onError)
  local prev,oldSession,oldBlock,oldClient=ctx,rex.session_id,rex.block_id,rex.client_id
  ctx=context or ctx
  rex.session_id,rex.block_id,rex.client_id=ctx.session_id,ctx.block_id,ctx.client_id
  local function dispatch(event)
    for _,fn in ipairs(handlers[event] or {}) do
      if onError then
        local ok,err=pcall(fn,ctx,ev)
        if not ok then onError(err) end
      else fn(ctx,ev) end
    end
  end
  local ok,err=pcall(function()
    dispatch(name)
    if ev.type=="block_event" then
      dispatch(ev.creator_name.."."..ev.name)
      if name~="block_event" then dispatch("block_event") end
    end
  end)
  ctx,rex.session_id,rex.block_id,rex.client_id=prev,oldSession,oldBlock,oldClient
  if not ok then error(err,0) end
end
function _dispatch(name,fields) _emit(name,_event(name,fields)) end
-- CLI actions deliberately have no rex.session_id global. Resolve the
-- command against the same action context as rex.session.* without
-- modifying an options table that might be reused in another tab.
local function sessionExec(argv, opts)
  if ctx.session_id and (opts==nil or type(opts)=="table" and not opts.session_id) then
    local resolved={session_id=ctx.session_id}
    for k,v in pairs(opts or {}) do resolved[k]=v end
    opts=resolved
  end
  return _session_exec(argv,opts)
end
rex.exec=setmetatable({session=sessionExec,start=_start},{__call=function(_,argv,opts)return _exec(argv,opts) end})
rex.log=_log
rex.match=setmetatable({}, {__index=function(_,k)
  if k == "under" then return function(dir) return {match=k,dir=dir} end end
  return setmetatable({match=k},{__call=function(_,options)
    local item = {match=k}
    for field,v in pairs(options) do item[field]=v end
    return item
  end})
end})
