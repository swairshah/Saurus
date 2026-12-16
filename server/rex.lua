-- Shared Lua API. The host supplies _rpc, _exec, _prompt and the JSON codec.
local actions, bindings, handlers, modeOrder = {}, {}, {}, {}
local steps, registered, handles, inspected = {}, {}, {}, {}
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
function _keys()
  -- Inspection handles can only be used while the file loads.
  if not _loading() then inspected={} end
  return {steps=steps,actions=registered}
end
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
  local at = source()
  if type(k)~="string" then
    _diagnostic("error",at,"rex.set: expected the setting's name as a string, got "..type(k))
    return
  end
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
  if args.type~=nil then
    -- Full schemas, like shorthand, belong to the action as registered.
    local json,err=_encode(args)
    if not json then return nil,'field "args": '..err:gsub("^rex.json.encode: ","") end
    return _decode(json)
  end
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
local actionFields={name=true,title=true,run=true,description=true,category=true,
                    keywords=true,args=true,repeats=true}
local function nonempty(s)
  if s~="" then return s end
end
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
  for _,field in ipairs({"repeats","category","description","keywords"}) do
    local kind=field=="repeats" and "boolean" or "string"
    if a[field]~=nil and type(a[field])~=kind then
      return problem(('field %q must be a %s, got %s'):format(field,kind,type(a[field])))
    end
  end
  local unsupported={}
  for field in pairs(a) do
    if type(field)~="string" then return problem("field names must be strings, got "..type(field)) end
    if not actionFields[field] then table.insert(unsupported,field) end
  end
  local schema,err
  if a.args~=nil then
    schema,err=argumentSchema(a.args)
    if err then return problem(err) end
  end
  table.sort(unsupported)
  for _,field in ipairs(unsupported) do
    _diagnostic("warning",at,('rex.action: field %q is not supported by this version of Saurus and was ignored'):format(field))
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
  meta.actions[a.name]={title=a.title,category=nonempty(a.category) or "Actions",
    description=nonempty(a.description),keywords=nonempty(a.keywords),args=schema,repeats=a.repeats or nil}
end
local modeSources = {}
local function modeProblem(name)
  if type(name)~="string" then return "expected a string, got "..type(name) end
  if name=="" then return "a mode needs a name" end
  if name=="root" then return 'mode name "root" is reserved for bindings outside every mode' end
  if not name:match("^[a-z0-9_-]+$") then
    return ('mode name %q may contain only lowercase letters, digits, underscores and hyphens'):format(name)
  end
end
local function declareMode(name,opts,at,full)
  if not meta.modes[name] then table.insert(modeOrder,name) end
  meta.modes[name]={name=name,exclusive=opts and opts.exclusive or false,source=at}
  modeSources[name]={file=full,explicit=opts~=nil}
end
local function forgetMode(name)
  meta.modes[name],modeSources[name]=nil,nil
  for i,v in ipairs(modeOrder) do if v==name then table.remove(modeOrder,i);break end end
end
function rex.mode(name,opts)
  loadOnly("mode")
  local at,full=source(),source(true)
  local function problem(msg) _diagnostic("error",at,"rex.mode: "..msg) end
  local err=modeProblem(name)
  if err then return problem(err) end
  if opts==nil then opts={} end
  if type(opts)~="table" then return problem("expected a table, got "..type(opts)) end
  if opts.exclusive~=nil and type(opts.exclusive)~="boolean" then
    return problem('option "exclusive" must be a boolean, got '..type(opts.exclusive))
  end
  for key in pairs(opts) do
    if type(key)~="string" then return problem("option names must be strings, got "..type(key)) end
    if key~="exclusive" then
      _diagnostic("warning",at,('rex.mode: option %q is not supported by this version of Saurus and was ignored'):format(key))
    end
  end
  local prior=modeSources[name]
  if prior and prior.explicit then
    _diagnostic("warning",at,('mode %q is already declared at %s, so this declaration replaces its options'):format(name,prior.file),name)
  end
  declareMode(name,opts,at,full)
  record{op="mode",mode=name,exclusive=opts.exclusive or false,source=at}
end
-- A slash in a chord (cmd+/) or sequence is a key, not a mode delimiter.
local function parsePath(key)
  local mode,suffix=key:match("^([^+>/]+)/(.*)$")
  if mode then
    local err=modeProblem(mode)
    if err then return nil,err end
    if suffix=="" then return nil,('%q names mode %q but no key after the slash'):format(key,mode) end
  end
  local normalized,keys=_normalize_keys(suffix or key)
  return normalized,keys,mode
end
local function copyArguments(args)
  if args==nil then return end
  local json,err=_encode(args)
  if not json then error("binding arguments: "..err:gsub("^rex.json.encode: ",""),3) end
  return _decode(json)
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
  if type(action)~="function" then loadOnly("bind") end
  local at,full=source(),source(true)
  local function problem(msg)
    if not _loading() then error("rex.bind: "..msg,3) end
    _diagnostic("error",at,"rex.bind: "..msg)
  end
  if type(key)~="string" then return problem("expected a string, got "..type(key)) end
  if type(action)~="string" and type(action)~="function" then
    return problem("expected an action name or function, got "..type(action))
  end
  if args~=nil and type(args)~="table" then return problem("expected a table, got "..type(args)) end
  if action=="" then error("action name is required",2) end
  local normalized,keys,mode=parsePath(key)
  if not normalized then
    if _loading() then _diagnostic("error",at,keys) end
    return
  end
  args=copyArguments(args)
  local b={key=normalized,mode=mode,args=args,source=at,file=full}
  key=path(b)
  if type(action)=="function" then
    if mode then
      if not _loading() then error("rex.bind: a mode requires a named action",2) end
      _diagnostic("error",at,('rex.bind: %q binds a function, but a binding in a mode can only bind an action by name, so define one with rex.action and bind that'):format(key),mode)
      return
    end
    b.fn=action
  else
    b.action=action
  end
  if mode and not meta.modes[mode] then declareMode(mode,nil,at,full) end
  table.insert(bindings,b)
  if not _loading() then return end
  handles[b]=record{op="bind",key=b.key,keys=keys,handler=b.fn and true or nil,mode=mode,action=b.action or "client.key.forward",source=at,args=b.args}
  refreshBinding(key)
end
function rex.unbind(key,target)
  local at=source()
  local changing=not _loading()
  local function problem(msg)
    if changing then error("rex.unbind: "..msg,3) end
    _diagnostic("error",at,"rex.unbind: "..msg)
    return 0
  end
  local one,mode,group
  if type(key)=="table" then
    loadOnly("unbind")
    one=inspected[key]
    if one then
      if not handles[one] then return problem("this binding from rex.bindings was already removed") end
      group=one.mode
    else
      local expected="expected { mode = name } or a binding from rex.bindings"
      for k in pairs(key) do
        if k~="mode" then return problem(expected..(", but the table has the field %q"):format(tostring(k))) end
      end
      mode=key.mode
      if mode==nil or mode=="" then return problem(expected) end
      if type(mode)~="string" then return problem('field "mode" must be a string, got '..type(mode)) end
      local err=modeProblem(mode)
      if err then return problem(err) end
      record{op="remove",mode=mode,source=at}
    end
  else
    if type(key)~="string" then return problem("expected a string, got "..type(key)) end
    if target~=nil and type(target)~="string" and type(target)~="function" then
      return problem("expected an action name or function, got "..type(target))
    end
    if target=="" then error("action name is required",2) end
    local normalized,keys
    normalized,keys,group=parsePath(key)
    if not normalized then
      if not changing then _diagnostic("error",at,keys) end
      return 0
    end
    key=group and group.."/"..normalized or normalized
    if not changing and type(target)~="function" then
      record{op="remove",key=normalized,keys=keys,mode=group,action=target,source=at}
    end
  end
  local n=0
  for i=#bindings,1,-1 do
    local b=bindings[i]
    local matches=not one and not mode and path(b)==key and
      (target==nil or target==b.fn or target==b.action)
    if (mode and b.mode==mode) or one==b or (matches and (not changing or b.fn)) then
      if not changing and handles[b] then handles[b].op="skip" end
      handles[b]=nil
      table.remove(bindings,i)
      n=n+1
    end
  end
  if changing then return n end
  if mode then
    for k in pairs(meta.bindings) do if k:sub(1,#mode+1)==mode.."/" then meta.bindings[k]=nil end end
    forgetMode(mode)
  elseif one then refreshBinding(path(one))
  elseif n>0 or not target or not meta.bindings[key] then
    refreshBinding(key)
    if n==0 and type(target)=="string" then meta.bindings[key].target=target end
  end
  if group and modeSources[group] and not modeSources[group].explicit then
    for _,b in ipairs(bindings) do if b.mode==group then return n end end
    forgetMode(group)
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
  local result,at={},source()
  local function problem(msg)
    _diagnostic("error",at,"rex.bindings: "..msg)
    return result
  end
  if filter==nil then filter={} end
  if type(filter)~="table" then return problem("expected a table, got "..type(filter)) end
  for field,v in pairs(filter) do
    if type(field)~="string" then return problem("field names must be strings, got "..type(field)) end
    if field~="key" and field~="action" and field~="mode" then
      return problem(('unknown field %q'):format(field))
    end
    if type(v)~="string" then return problem(('field %q must be a string, got %s'):format(field,type(v))) end
  end
  if filter.mode then
    local err=modeProblem(filter.mode)
    if err then return problem(err) end
  end
  local key
  if filter.key then
    local err,mode
    key,err,mode=parsePath(filter.key)
    if mode then
      return problem(('field "key" %q names mode %q, which belongs in the field "mode"'):format(filter.key,mode))
    end
    if not key then return problem(err) end
  end
  for _,b in ipairs(bindings) do
    if (not key or b.key==key) and (not filter.mode or filter.mode==b.mode)
        and (not filter.action or filter.action==b.action) then
      -- Keep the identity private so edits to an inspection result never
      -- change the active keymap or redirect a later unbind.
      local row={key=b.key,mode=b.mode,source=b.file,action=b.action,fn=b.fn,args=copyArguments(b.args)}
      inspected[row]=b
      table.insert(result,row)
    end
  end
  return result
end
function rex.modes()
  loadOnly("modes")
  local t={}
  for _,name in ipairs(modeOrder) do
    table.insert(t,{name=name,exclusive=meta.modes[name].exclusive,source=modeSources[name].file})
  end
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
