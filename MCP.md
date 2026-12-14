# TCP Viewer MCP commands

MCP and `tcpviewer-cli` use the same app command handlers. MCP requires TCP Viewer to be running with MCP Server enabled. Without PRO, MCP clients get 50 free tool calls each time TCP Viewer launches; PRO unlocks unlimited tool calls. `get_app_status` reports `free_tool_calls_remaining` while unlicensed. The CLI keeps its existing background launch and licensing behavior.

Start with `list_workspaces` or `list_tabs` to discover `workspace_id`, `tab_id`, and `pane_id`. Add these optional selectors to capture, packet, export, and analysis commands. Missing selectors use the current selection. Explicit targets preserve the selected tab and focused pane; invalid or stale IDs fail.

| Tools | Purpose |
|---|---|
| `list_workspaces`, `list_tabs` | Discover live/offline tabs, ordering, selected IDs, and primary/secondary panes |
| `create_tab`, `select_tab`, `move_tab`, `close_tab` | Create, select, reorder, and close tabs |
| `get_pane`, `update_pane`, `focus_pane` | Read and update source selection, filters, selected packet, and Packets/Overview mode |
| `set_split_view` | Explicitly enable or disable a second pane with `enabled` |
| `list_sources` | Page through source IDs for apps, domains, files, and other sidebar selections |
| `get_overview_statistics` | Read complete Overview dashboard data without opening its view |
| `get_endpoint_statistics` | Read Apps, Domains, IPv4, IPv6, TCP, or UDP endpoint statistics |
| `follow_stream` | Read the TCP/UDP stream containing a packet, including DNS traffic |
| `import_capture`, `export_session` | Import capture files into offline tabs and export targeted sessions |
| `get_diff_pool`, `add_diff_packets`, `remove_diff_packets` | Read the Diff pool, snapshot packets into it, and remove items |
| `update_diff_pool`, `open_diff_view` | Choose the Left/Right items, display mode, and content the Diff window shows, and open that window |
| `compare_diff_packets` | Read the differences between two pool items as a unified text diff or byte ranges |
| `get_tls_decryption`, `update_tls_decryption` | Read or change the TLS key log file that decrypts HTTPS, TLS and QUIC in every capture |
| `list_devices`, `start_device_capture`, `stop_device_capture` | List iPhones, iPads and Android devices connected to this Mac, and capture them alongside this Mac's traffic |

Existing tools remain available. `get_capture_overview` still returns capture status and controls. `query_packets` remains a read-only packet query; `update_pane` changes the app's display filters. `start_capture.capture_filter` is the separate persistent BPF filter controlling future collection.

## Example workflow

These are `tools/call` parameter objects. Discover the workspace and its tabs first:

```json
{"name":"list_workspaces","arguments":{}}
```

```json
{"name":"list_tabs","arguments":{"workspace_id":"WORKSPACE_UUID"}}
```

```json
{"name":"create_tab","arguments":{"workspace_id":"WORKSPACE_UUID"}}
```

```json
{"name":"set_split_view","arguments":{"tab_id":"TAB_UUID","enabled":true}}
```

```json
{"name":"get_pane","arguments":{"pane_id":"SECONDARY_PANE_UUID"}}
```

```json
{"name":"list_sources","arguments":{"pane_id":"SECONDARY_PANE_UUID","limit":50}}
```

```json
{"name":"update_pane","arguments":{"pane_id":"SECONDARY_PANE_UUID","quick_filters":["dns"],"mode":"packets"}}
```

```json
{"name":"query_packets","arguments":{"pane_id":"SECONDARY_PANE_UUID","scope":"displayed","limit":20}}
```

```json
{"name":"get_endpoint_statistics","arguments":{"pane_id":"SECONDARY_PANE_UUID","scope":"displayed","group":"udp","sort":"bytes","order":"desc","limit":50}}
```

```json
{"name":"follow_stream","arguments":{"tab_id":"TAB_UUID","packet_id":"123","protocol":"udp","encoding":"text"}}
```

```json
{"name":"get_overview_statistics","arguments":{"tab_id":"TAB_UUID"}}
```

Selection and ordering are explicit actions:

```json
{"name":"select_tab","arguments":{"tab_id":"TAB_UUID"}}
```

```json
{"name":"focus_pane","arguments":{"pane_id":"SECONDARY_PANE_UUID"}}
```

```json
{"name":"move_tab","arguments":{"tab_id":"TAB_UUID","index":0}}
```

```json
{"name":"import_capture","arguments":{"paths":["/tmp/example.pcapng"],"tab_id":"TAB_UUID","confirm":true}}
```

```json
{"name":"export_session","arguments":{"tab_id":"TAB_UUID","path":"/tmp/example.tcpviewsession"}}
```

```json
{"name":"close_tab","arguments":{"tab_id":"TAB_UUID","confirm":true}}
```

Replace UUID placeholders with discovery results and packet IDs with query results. New tabs remain unselected unless `select=true`. Import defaults to creating and selecting an offline tab; explicit replacement preserves selection and requires `confirm=true`. Closing the last tab stops capture and closes its window. Additional tabs and opening split view keep their PRO restrictions.

Pane updates preserve omitted fields. `packet_id=null` clears selection. Empty display/Wireshark strings or an empty structured-filter group clear those filters. `quick_filters=[]` clears protocol quick filters. Endpoint statistics rows return an `endpoint` object that can be passed unchanged to `update_pane`; `endpoint=null` clears that drill-down filter. See [CLI command reference](CLI.md) for filter fields, groups, sorting, limits, and equivalent shell commands.

## Diff

The Diff pool is the same app-wide pool the Diff window shows, so items added here appear there and the reverse. Only `add_diff_packets` accepts `workspace_id`, `tab_id`, and `pane_id`; the other Diff tools reject target selectors.

```json
{"name":"add_diff_packets","arguments":{"tab_id":"TAB_UUID","packet_ids":["12","40"]}}
```

```json
{"name":"compare_diff_packets","arguments":{"left_entry_id":"ENTRY_UUID","right_entry_id":"ENTRY_UUID","content":"details","context":3}}
```

```json
{"name":"update_diff_pool","arguments":{"left_entry_id":"ENTRY_UUID","right_entry_id":"ENTRY_UUID","display_mode":"unified","content":"details"}}
```

```json
{"name":"open_diff_view","arguments":{}}
```

```json
{"name":"remove_diff_packets","arguments":{"entry_ids":["ENTRY_UUID"]}}
```

`add_diff_packets` snapshots packets without opening the Diff window and returns `entry_ids` in request order. A packet already in the pool returns its existing entry. In an empty pool the first two packets become Left and Right; later additions keep the current sides. To compare across captures, add from one tab and then from another. Free allows 2 items and PRO 500. A call that would exceed the limit, or that names an unknown packet, adds nothing.

Each item reports `status` as `loading`, `ready`, or `failed`, its `side`, and `source_available`, which is false once its capture closed or was replaced. Snapshots stay comparable after that. An `entry_id` is valid until its item is removed; adding the same packet again creates a new one.

`compare_diff_packets` is read-only. Omitted `left_entry_id`, `right_entry_id`, and `content` use the pool's current Left, Right, and content, so a call without arguments returns what the Diff window shows. It waits up to 10 seconds for items that are still loading. `details` returns `diff`, a unified line diff of the decoded fields, with `context` unchanged lines (0 to 20, default 3) around each change. `bytes` returns `changes` with offsets, lengths, and hex previews of up to 256 bytes per side. `limit` caps the returned diff lines or byte changes at 1 to 5,000, default 1,000, and `truncated` reports a capped result. Details compare the first 2,000 lines of each packet; `lines_truncated` reports a longer packet.

`update_diff_pool` preserves omitted fields. `left_entry_id` and `right_entry_id` accept an entry ID or `null` to clear that side. Each side holds one item, so assigning an item moves it. `display_mode` is `side_by_side` or `unified`; `content` is `details` or `bytes`. `remove_diff_packets` takes `entry_ids`, or `all=true` with `confirm=true`, and never changes captured packets. `open_diff_view` shows the Diff window without activating the app.

## TLS decryption

TCP Viewer decrypts TLS, DTLS and QUIC with an NSS key log file (`SSLKEYLOGFILE`), such as the one Proxyman writes with Tools › TLS Key Logging. The key log is app-wide, like Settings › TLS, so both tools reject target selectors.

```json
{"name":"get_tls_decryption","arguments":{}}
```

```json
{"name":"update_tls_decryption","arguments":{"key_log_path":"/Users/me/Desktop/tlskeylog.txt"}}
```

`get_tls_decryption` returns `enabled`, `decrypting`, and `key_log` with the file's `path`, `status` (`ready`, `waiting_for_keys`, `reading`, `missing`, `unreadable`, or `not_key_log`), `tls_connection_count`, `key_count`, and `byte_count`. Key contents are never returned.

`update_tls_decryption` takes `key_log_path` (absolute; an empty string removes the key log), `enabled`, and `decrypt_open_captures_again`. TCP Viewer checks that the file is a key log before using it; a rejected file changes nothing. It saves only the path and dissects open captures again, so decrypted packets read as `HTTP` or `HTTP2` in `query_packets` and their headers and bodies appear in `get_packet_details`, scrubbed by redaction like other decoded values. A running live capture decrypts new connections at once and the rest when it stops.

## Connected devices

TCP Viewer captures an iPhone or iPad plugged in over USB (iOS/iPadOS 27 or later, through its Remote Virtual Interface) and an Android phone or emulator that adb sees (through `tcpdump` as root). A device joins the live capture next to this Mac's own interface, exactly as the Device page's Start Capturing does.

```json
{"name":"list_devices","arguments":{}}
```

```json
{"name":"start_device_capture","arguments":{"device_id":"emulator-5554"}}
```

```json
{"name":"query_packets","arguments":{"filters":[{"field":"interface","operator":"equals","value":"adb:emulator-5554"}],"limit":20}}
```

```json
{"name":"stop_device_capture","arguments":{"device_id":"emulator-5554"}}
```

`list_devices` reads both device lists fresh, starting adb's server if it isn't running, and returns `devices` plus `apple_tools` and `android_tools`. Each device has:

- `id`: the iPhone's UDID or the adb serial, for `start_device_capture`.
- `name`, `kind` (`iphone`, `ipad`, `android`), `platform`, `os_version`, `model`.
- `connection`: `usb`, `emulator`, or `wifi`.
- `status`: `ready` when it can be captured now. Otherwise one of `not_trusted`, `developer_mode_off`, `os_too_old`, `usb_debugging_not_allowed`, `offline`, `wifi_debugging`, `needs_root`, `unavailable`, `xcode_missing`, `xcode_not_set_up`, `devicectl_failed`, `adb_missing`, with a `message` telling the user what to do on the device or Mac.
- `capturing`: whether the target tab captures it.
- `capture_interface_id`: `rvi@<UDID>` or `adb:<serial>`, which the device's packets carry as `interface_id`. Filter `query_packets` on the `interface` field with it to read only that device's packets.

`start_device_capture` takes `device_id` and the usual target selectors, and needs the live tab. When a capture is running, the device joins it and no packets are cleared. When nothing is capturing, this Mac's capture starts first, which clears the packet list like `start_capture`. It waits until the device is captured, up to about 25 seconds, or fails with the device's message, for example to trust this Mac, turn on Developer Mode, or allow USB debugging. It never changes what the pane shows. A device that is already captured returns success.

`stop_device_capture` stops one device. This Mac's capture and the other devices carry on, and the device's packets stay. `stop_capture` still stops everything. Android needs root: use an emulator with a Google APIs system image, or a rooted phone. Wi-Fi debugging isn't supported, because `tcpdump` would capture its own adb traffic.

## Privacy and bounded work

All new MCP responses honor the current redaction setting. With redaction enabled, `compare_diff_packets` scrubs decoded values before comparing them and sets `redacted=true`, so differences inside scrubbed values are not reported; byte comparison is blocked, like `get_packet_bytes`. Follow Stream returns record metadata with `payload_redacted=true` and omits each record's `data` field while redaction is enabled. Raw stream payloads require redaction to be disabled in settings. Privacy is checked again before asynchronous results are returned.

Follow Stream retains the 250,000-candidate, 4 MiB, and 10,000-record limits. Endpoint and source lists return at most 500 rows per page. Overview uses the same bounded top lists as the dashboard. Its timeline has at most 240 consecutive slots of a round width (1 s, 5 s, 1 min, …), including empty slots; the dashboard charts use 60. Protocol names come from the packet table's Protocol column, for example `TLSv1.3` or `QUIC`. Complete-source analysis reads bounded packet chunks through a fixed watermark and permits one analysis per source at a time. It does not install recurring full-capture scans or open Statistics/Follow windows.

Changes to a target's capture or lifetime can cancel a pending command. An analysis that cannot reconcile metadata changes returns an error instead of inconsistent totals. Analysis has a 100-second work deadline; the MCP bridge retains its existing command timeout. Long native operations may finish after a transport timeout.
