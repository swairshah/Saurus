-- A script runs its timers and event handlers on the same VM as its
-- top-level code. The Go side only enqueues events and wakes the VM.
local timers, listening = {}, false
local on = rex.on
function rex.on(event,fn) on(event,fn);listening=true end
local function timer(delay,fn,repeats)
  assert(type(fn)=="function" and type(delay)=="number" and delay>=0 and (delay>0 or not repeats),"invalid timer")
  local count=0
  for _ in pairs(timers) do count=count+1 end
  assert(count<1024,"too many timers")
  local token={}
  function token:cancel() timers[self]=nil end
  function token:active() return timers[self]~=nil end
  timers[token]={at=_now()+delay,fn=fn,delay=repeats and delay}
  return token
end
function rex.after(delay,fn) return timer(delay,fn,false) end
function rex.every(delay,fn) return timer(delay,fn,true) end
function rex.stop(code) _end_script(code or 0) end
local function context(origin,data)
  return {origin=origin,session_id=data.session_id or rex.session_id,block_id=data.block_id or rex.block_id,client_id=data.client_id or rex.client_id}
end
local function matches(filter,ev,ctx)
  if type(filter)=="function" then return filter(ev,ctx) end
  for k,v in pairs(filter or {}) do
    if type(v)=="table" and v._handle then v=v.id end
    if ev[k]~=v then return false end
  end
  return true
end
local function pump(name,filter,timeout)
  local deadline=timeout and _now()+timeout or math.huge
  while true do
    local now=_now()
    local due=deadline
    for token,t in pairs(timers) do
      if t.at<=now then
        if t.delay then t.at=now+t.delay else token:cancel() end
        local ok,err=pcall(t.fn,context("timer",{}))
        if not ok then
          if _stopped() then error(err,0) end
          print(err)
        end
        -- A callback can register an earlier timer.
        due=now
      else due=math.min(due,t.at) end
    end
    if name==false and not listening and next(timers)==nil then return end
    if _now()>=deadline then return nil,"timeout" end
    local msg=_next_event(math.min(60,math.max(0,due-_now())))
    if msg then
      local ev=_event(msg.name,msg.data)
      local ctx=context("event",ev)
      _emit(msg.name,ev,ctx)
      if _matches_event(msg.name,ev,name) and matches(filter,ev,ctx) then return ev,ctx end
    end
  end
end
function rex.wait(name,filter,timeout)
  if type(filter)=="number" then timeout,filter=filter,nil end
  return pump(name,filter,timeout)
end
function rex.sleep(seconds) pump(nil,nil,seconds) end
function _drain() pump(false) end
function rex.client.queue(name,args)
  assert(rex.client_id,"no client")
  assert(rex.client.perform{action=name,args=args or {}})
end
local invoke=rex.invoke
function rex.invoke(name,args)
  if _has_action(name) then return invoke(name,args) end
  local v,e=_invoke_config(name,args or {})
  if not v then return nil,e end
  return v.result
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
