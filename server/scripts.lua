-- A script runs its timers and event handlers on the same VM as its
-- top-level code. The Go side only enqueues events and wakes the VM.
local timers, listening = {}, 0
local cli = _script_notice~=nil
local on = rex.on
function rex.on(event,fn)
  if cli and not _loading() then error("rex.on: handlers are registered while the script loads",3) end
  on(event,fn)
  listening=listening+1
end
local timerMethods={}
function timerMethods:cancel() timers[self]=nil end
function timerMethods:active() return timers[self]~=nil end
local timerMeta={__index=timerMethods}
local function timer(delay,fn,repeats)
  assert(type(fn)=="function" and type(delay)=="number" and delay>=0 and (delay>0 or not repeats),"invalid timer")
  local count=0
  for _ in pairs(timers) do count=count+1 end
  assert(count<1024,"too many timers")
  local token=_timer_token(timerMeta)
  timers[token]={at=_now()+delay,fn=fn,delay=repeats and delay}
  return token
end
function rex.after(delay,fn) return timer(delay,fn,false) end
function rex.every(delay,fn) return timer(delay,fn,true) end
function rex.stop(code) _end_script(code or 0) end
local function context(origin,data)
  if cli and origin=="event" then
    return {origin=origin,session_id=data.session_id,block_id=data.block_id,client_id=data.client_id}
  end
  return {origin=origin,session_id=data.session_id or rex.session_id,block_id=data.block_id or rex.block_id,client_id=data.client_id or rex.client_id}
end
local function matches(filter,ev,ctx)
  if type(filter)=="function" then return filter(ev,ctx) end
  for k,v in pairs(filter or {}) do
    if type(v)=="userdata" and getmetatable(v)=="rex.block_handle" then v=v.id end
    if ev[k]~=v then return false end
  end
  return true
end
local function pump(name,filter,timeout,failFast)
  local deadline=timeout and _now()+timeout or math.huge
  -- The CLI runs handlers after the script or current handler returns.
  -- Sleeping leaves the queue alone. A wait with listeners scans ahead
  -- without consuming the handlers' copies, including the matching event.
  local callbacks=not cli or name==false
  local mode=""
  if not callbacks then
    if name==nil then mode="sleep"
    elseif listening>0 then mode="wait" end
  end
  local state={}
  local function callbackError(err)
    if _stopped() then error(err,0) end
    if cli then _script_notice("Error: "..tostring(err)) else print(err) end
    state.failed=true
  end
  while true do
    local now=_now()
    if now>=deadline then return nil,"timeout" end
    local due=deadline
    if callbacks then
      -- Select by deadline even when the VM wakes after several timers
      -- became ready. One callback may cancel another or install a new one.
      local token,t
      for key,item in pairs(timers) do
        if item.at<due then token,t,due=key,item,item.at end
      end
      if t and due<=now then
        if t.delay then t.at=now+t.delay else token:cancel() end
        local ok,err=pcall(t.fn,context("timer",{}))
        if not ok then callbackError(err) end
        if failFast and state.failed then rex.stop(1) end
      end
    end
    if name==false and listening==0 and next(timers)==nil then return end
    local msg=_next_event(math.min(60,math.max(0,due-_now())),mode,callbacks)
    if msg then
      local ev=msg.event or _event(msg.name,msg.data)
      local ctx=context("event",ev)
      if callbacks then
        _emit(msg.name,ev,ctx,cli and callbackError or nil)
        if failFast and state.failed then rex.stop(1) end
      end
      if _matches_event(msg.name,ev,name) and matches(filter,ev,ctx) then return ev,ctx end
    end
  end
end
function rex.wait(name,filter,timeout)
  if type(filter)=="number" then timeout,filter=filter,nil end
  _listen()
  return pump(name,filter,timeout)
end
function rex.sleep(seconds) pump(nil,nil,seconds) end
function _drain(seconds,failFast,scope)
  if listening>0 then _listen() end
  if cli then
    local count=0
    for _ in pairs(timers) do count=count+1 end
    if listening>0 then
      _script_notice(("listening: %d handler%s, %s; Ctrl-C to stop"):format(listening,listening==1 and "" or "s",scope))
    elseif count>0 then
      _script_notice(("running: %d timer%s; Ctrl-C to stop"):format(count,count==1 and "" or "s"))
    else return end
  end
  pump(false,nil,seconds and seconds>0 and seconds or nil,failFast)
end
function rex.client.queue(name,args)
  local item,err=_queue_item(name,args)
  if not item then error(err,2) end
  if _deliver_action then
    local ok,why=_deliver_action(item)
    if not ok then error(("rex.client.queue: performing %q: %s"):format(item.action,why),2) end
    return
  end
  assert(rex.client_id,"no client")
  assert(rex.client.perform(item))
end
rex.log=function(...)
  local n=select("#",...)
  local level=n>1 and (...) or "info"
  if level~="debug" and level~="info" and level~="warn" and level~="error" then
    error(("rex.log: level must be debug, info, warn or error, got %q"):format(tostring(level)),2)
  end
  local fields={}
  for i=n>1 and 2 or 1,n do fields[#fields+1]=tostring(select(i,...)) end
  _script_log(level,table.concat(fields,"\t"))
end
