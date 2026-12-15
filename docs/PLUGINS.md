# Executable block plugins

The [counter](../examples/counter.go) is a small server you can build with the module in `server/`. The [integration test](../scripts/check_plugins.py) drives it through the same CLI calls on Saurus and the installed Rex 1.0.2-preview.3 helper. The protocol description below comes from messages observed by our own test plugin. It covers the revision 41 subset exercised by those tests.

## Starting a process

1. Install an explicitly trusted program using `--block-dir DIR`. Saurus also accepts `rex.plugin` in the server Lua configuration. A program runs with the server user's permissions. Config check evaluates trusted Lua but does not start the declared programs. The report omits plugin arguments, environment entries and settings.
2. Bind a private Unix socket. Write one newline-terminated JSON object to the descriptor named by the `REX_BLOCKSERVER_INFO_FD` environment variable, then close that descriptor. For example, `{"base_url":"http://localhost","network":"unix","addr":"/private/path/control.sock"}`. Saurus also accepts numeric loopback TCP addresses. Its client connects only to the announced socket. The base URL supplies the HTTP host and path.
3. Upgrade `/api/control` with WebSocket subprotocol `rex.control.v1`. The server sends `{"type":"hello","api_revision":41}`. Send a `welcome` with client, host, negotiated revision, carrier and message limit information. See the example for all fields used in the test.
4. Expect a request for `block_creator.list`. Send a `response` with the same `id` and a `payload.creators` array. Each creator has a name, title, flavors, an API and optional description. The server advertises the creator under its own host ID. Define the flavor ID as the creator name followed by a dot and the short name. Method definitions can include `input_schema`, `output_schema` and a description. Event definitions can include `payload_schema`.

## Lifecycle

| Method | Request and reply |
| --- | --- |
| `block.create` | Accept `session_id`, `block_id`, `flavor` and any `options`. Return the supplied `block_id`. |
| `block.event` | Receive `block_id` and an `event` with a `type` and a `payload`. Receive attachment, owner, view, focus, client and related block events here. Reply even when ignoring an event. |
| `block.method` | Read `block_id`, the short `method` and `args`. The response payload is the method result. |
| `block.snapshot` | Write files under the supplied temporary `dir` for this `block_id`. Finish writing before sending the reply. |
| `block.restore` | Read the saved files from a fresh `dir`. The request includes the original creation options and ID. Acknowledge the ID as for `block.create`. |
| `block.close` | Release the named block and acknowledge the request. |

Saurus can receive a declared notification as a `block_event` with a block ID, event name and payload. The server checks that the live process owns that block and sets its creator and session. Acknowledgements and events share one control connection. Operations have bounded queues and timeouts. Saurus retries failed launches with a delay, and keeps working processes when a replacement cannot start. A method that had already reached a process when it crashed might have run. Saurus never automatically reissues it.

## Recovery and differences

The default Saurus profile keeps creation options and snapshots inside its private state file. Avoid putting secrets in block options. Each block can save up to 512 regular files and 16 MiB of content. State is saved after changes and at graceful shutdown. A sudden exit can lose changes made after the last snapshot. If restore fails, the server tries to recreate the block with its original options. A missing creator leaves an unavailable block in the layout. Enabling the creator again can restore it.

The [Rex CLI reference](https://www.superlogical.com/rex/docs/reference/cli) and [API reference](https://www.superlogical.com/rex/docs/reference/api) also describe plugin features in newer builds. The installed helper accepted discovery by directory. Its configuration checker rejected `rex.plugin`, and `server.plugin_restart` was absent from the local API catalog. The Lua declaration, settings environment variable, local restart operation and Mac method pane are Saurus implementations. Their exact equivalence to later Rex versions is unverified. The installed helper returned an unimplemented-command error for `block new` and `block stream`. Tests use `session.new_block` and `session.new_window`. The example has no streaming data provider. Arbitrary plugin streams and plugin-specific rendering are outside the verified protocol.
