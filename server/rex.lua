-- Shared Lua API. The host supplies _rpc, _exec, _prompt and the JSON codec.
local actions, bindings, handlers, modeOrder = {}, {}, {}, {}
local meta = { actions={}, bindings={}, modes={}, hosts={}, settings={} }
local ctx, queue = {}, {}
rex = { json={encode=_encode,decode=_decode}, ui={}, layout={}, args={} }
saurus = rex
function _context(c, args)
  ctx, queue = c, {}
  rex.session_id, rex.block_id, rex.client_id, rex.args = c.session_id, c.block_id, c.client_id, args or {}
end
function rex.set(k,v) meta.settings[k] = v end
function rex.action(a)
  assert(type(a.name)=="string" and type(a.title)=="string" and type(a.run)=="function","action needs name, title, run")
  actions[a.name]=a.run
  meta.actions[a.name]={title=a.title, category=a.category or "Actions", description=a.description, keywords=a.keywords, args=a.args,repeats=a.repeats}
end
local function source()
  local info=debug.getinfo(3,"Sl")
  if not info then return "init.lua" end
  return (info.source or "init.lua"):gsub("^@",""):match("[^/]+$")..":"..tostring(info.currentline)
end
local function declareMode(name,opts,at)
  assert(name:match("^[a-z0-9_-]+$"),"invalid mode name")
  if not meta.modes[name] then table.insert(modeOrder,name) end
  meta.modes[name]={name=name,exclusive=opts and opts.exclusive or false,source=at}
end
function rex.mode(name,opts) declareMode(name,opts,source()) end
local function path(b) return b.mode and b.mode.."/"..b.key or b.key end
local function refreshBinding(key)
  local action="__key_"..key
  actions[action]=nil
  for i=#bindings,1,-1 do
    local b=bindings[i]
    if path(b)==key then
      if b.fn then
        actions[action]=function(c,ev)
          return b.fn(c,{keybinding=ev.keybinding or key:match("[^>]+$"),prefix=ev.prefix or {},key=ev.key})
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
  local mode,suffix=key:match("^([%w_-]+)/(.+)$")
  local at=source()
  local b={key=suffix or key,mode=mode,args=args,source=at}
  if type(action)=="function" then
    assert(not mode,"a mode needs a named action")
    b.fn=action
  else
    assert(type(action)=="string" and action~="","expected action name or function")
    b.action=action
  end
  if mode and not meta.modes[mode] then declareMode(mode,nil,at) end
  table.insert(bindings,b)
  refreshBinding(key)
  return b
end
function rex.unbind(key,target)
  local one=type(key)=="table" and key.key and key
  local mode=type(key)=="table" and not one and key.mode
  local n=0
  for i=#bindings,1,-1 do
    local b=bindings[i]
    if (mode and b.mode==mode) or one==b or (not one and not mode and path(b)==key and
       (target==nil or target==b.fn or target==b.action)) then
      table.remove(bindings,i)
      n=n+1
    end
  end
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
function rex.bindings(filter)
  local result={}
  for _,b in ipairs(bindings) do
    local valid=true
    for name,v in pairs(filter or {}) do if b[name]~=v then valid=false end end
    if valid then table.insert(result,b) end
  end
  return result
end
function rex.modes()
  local t={}
  for _,name in ipairs(modeOrder) do table.insert(t,meta.modes[name]) end
  return t
end
local depth=0
function _has_action(name) return actions[name]~=nil end
function rex.invoke(name,args)
  if not actions[name] then return nil,"unknown action "..name end
  if depth>=16 then return nil,"action nesting limit" end
  local spec=meta.actions[name]
  args=args or {}
  if spec and spec.args and not spec.args.properties then
    for k,t in pairs(spec.args) do
      if type(t)=="string" then
        local v,kind=args[k],t:gsub("%?$","")
        if v==nil and t==kind then return nil,"missing argument "..k end
        if v~=nil then
          local matches=kind=="any" or type(v)==kind or (kind=="integer" and type(v)=="number" and v%1==0)
            or (kind=="array" or kind=="object") and type(v)=="table"
          if not matches then return nil,k.." expected "..kind end
        end
      end
    end
  end
  depth=depth+1
  local ok,value,err=pcall(actions[name],ctx,args)
  depth=depth-1
  if not ok then return nil,value end
  return value,err
end
function _perform(name,args)
  local result,err=rex.invoke(name,args)
  if result==nil and err then error(err,0) end
  return {result=result,queue=queue}
end
function _metadata() return meta end
function rex.call(method,args) return _rpc(method,args or {}) end
local function methods(prefix,default)
  return setmetatable({}, {__index=function(_,key)
    return function(a)
      a=a or {}
      if default and not a[default] then a[default]=ctx[default] end
      return _rpc(prefix.."."..key,a)
    end
  end})
end
rex.session=methods("session","session_id")
rex.client=methods("client","client_id")
function rex.client.queue(name,args)
  assert(ctx.client_id,"no client")
  table.insert(queue,{action=name,args=args or {}})
end
rex.block={}
function rex.block.call(creator,method,a)
  a=a or {}
  return _rpc("block.method",{session_id=a.session_id or ctx.session_id,block_id=a.block_id or ctx.block_id,method=method,creator_name=creator,args=a})
end
setmetatable(rex.block,{__call=function(_,target,creator)
  local b,err=_rpc("session.describe_block",{block_id=target or ctx.block_id,session_id=not target and ctx.session_id or nil})
  if not b then return nil,err end
  local handle={id=b.block.block_id,session_id=b.session_id,_handle=true}
  function handle:close() return _rpc("block.close",{block_id=self.id}) end
  function handle:event(ev) return _rpc("block.event",{block_id=self.id,event=ev}) end
  function handle:call(method,a)
    a=a or {};a.block_id=self.id;a.session_id=self.session_id
    return rex.block.call(creator,method,a)
  end
  return setmetatable(handle,{__index=function(_,k)return function(self,a)return self:call(k,a) end end})
end})
function rex.layout.block(spec) return {block=spec} end
for _,direction in ipairs({"horizontal","vertical"}) do
  rex.layout[direction]=function(r,a,b)return {split={direction=direction,ratio=r,before=a,after=b}} end
end
function rex.host(h)
  local addr=h.endpoint or h.endpoints[1]
  meta.hosts[h.label]={label=h.label,address=addr:gsub("^ssh://",""),host_id=h.id or h.label}
end
function rex.servers()
  local result={}
  for label in pairs(meta.hosts) do table.insert(result,label) end
  for _,h in ipairs(_rpc("hosts.list",{}).hosts or {}) do table.insert(result,h.label) end
  return result
end
function rex.ui.input(opts) return _prompt("input",opts) end
function rex.ui.pick(opts) return _prompt("pick",opts) end
function rex.on(name,fn)
  handlers[name]=handlers[name] or {};table.insert(handlers[name],fn)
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
  local creator,kind=name:match("^([^.]+)%.(.+)$")
  if creator then
    ev.creator_name=fields.creator_name or "com.superlogical."..creator
    ev.name=kind
    ev.type="block_event"
  else ev.type=name end
  ev.payload=payload
  return ev
end
function _matches_event(name,ev,filter)
  return filter==name or filter==ev.type or
    (ev.type=="block_event" and filter==ev.creator_name.."."..ev.name)
end
function _emit(name,ev,context)
  local prev,oldSession,oldBlock,oldClient=ctx,rex.session_id,rex.block_id,rex.client_id
  ctx=context or ctx
  rex.session_id,rex.block_id,rex.client_id=ctx.session_id,ctx.block_id,ctx.client_id
  local function dispatch(event)
    for _,fn in ipairs(handlers[event] or {}) do fn(ctx,ev) end
  end
  local ok,err=pcall(function()
    dispatch(name)
    if ev.type=="block_event" then
      dispatch(ev.creator_name.."."..ev.name)
      dispatch("block_event")
    end
  end)
  ctx,rex.session_id,rex.block_id,rex.client_id=prev,oldSession,oldBlock,oldClient
  if not ok then error(err,0) end
end
function _dispatch(name,fields) _emit(name,_event(name,fields)) end
rex.exec=setmetatable({session=_session_exec,start=_start},{__call=function(_,argv,opts)return _exec(argv,opts) end})
rex.log=function(...) print(...) end
rex.match=setmetatable({}, {__index=function(_,k)return setmetatable({match=k},{__call=function(_,v)return {match=k,options=v} end}) end})
