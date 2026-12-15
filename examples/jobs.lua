-- Run with ./dist/saurus do -e "$(cat examples/jobs.lua)" inside a session.
local chunks = {}
local job = assert(rex.exec.start({"/bin/cat"}, {
  stdin = true,
  stdout = function(data) table.insert(chunks, data) end,
}))
assert(job:write("Saurus\n"))
assert(job:close_stdin())
local finished = assert(job:wait(3))
assert(finished.ok)
local folder = assert(rex.exec.session({"/bin/pwd"}, {
  block = rex.block_id, max_bytes = 4096, timeout = 3,
}))
return { echo = table.concat(chunks), folder = folder.output }
