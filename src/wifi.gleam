//// Generic Wi-Fi station setup, plain-TCP HTTP GET client, and Port 80 HTTP server.
////
//// Design notes (AtomVM 0.8.0-dev on ESP32):
//// - All @external FFI bindings are kept private to isolate Dynamic values inside this module.
//// - Outgoing HTTP requests use `{active, true}` message delivery with a Selector timeout
////   instead of passive `gen_tcp:recv/2`, avoiding a race condition where fast HTTP responses
////   followed by server FIN packets cause passive recv to stall.
//// - `unwrap_ok/1` safely guards against `{error, Reason}` tuples (since `is_tuple/1` alone
////   returns True for both `{ok, Val}` and `{error, Reason}`).

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleam/erlang/process
import gleam/int
import gleam/io
import gleam/string
import secrets

// --- Private AtomVM / Erlang FFI ---

@external(erlang, "network", "wait_for_sta")
fn wait_for_sta(config: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "connect")
fn tcp_connect(host: Dynamic, port: Int, opts: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "listen")
fn tcp_listen(port: Int, opts: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "accept")
fn tcp_accept(listen_sock: Dynamic, timeout_ms: Int) -> Dynamic

@external(erlang, "gen_tcp", "recv")
fn tcp_recv(sock: Dynamic, len: Int) -> Dynamic

@external(erlang, "gen_tcp", "send")
fn tcp_send(sock: Dynamic, data: BitArray) -> Dynamic

@external(erlang, "gen_tcp", "close")
fn tcp_close(sock: Dynamic) -> Dynamic

@external(erlang, "erlang", "binary_to_list")
fn charlist(s: String) -> Dynamic

@external(erlang, "erlang", "iolist_to_binary")
fn to_string_bytes(val: Dynamic) -> String

@external(erlang, "erlang", "element")
fn erl_element(index: Int, tuple: Dynamic) -> Dynamic

@external(erlang, "erlang", "is_tuple")
fn is_tuple(val: Dynamic) -> Bool

@external(erlang, "erlang", "is_atom")
fn is_atom(val: Dynamic) -> Bool

@external(erlang, "erlang", "atom_to_binary")
fn atom_to_string(val: Dynamic) -> String

@external(erlang, "gleam_stdlib", "identity")
fn dynamic_to_int(val: Dynamic) -> Int

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

// --- Public API ---

/// Connects to Wi-Fi in STA mode using credentials from `secrets.gleam`.
/// Note: `network:wait_for_sta/1` expects a flat keyword list `[{ssid, ...}, {psk, ...}]`
/// (unlike `network:start/1`, which wraps options in `{sta, ...}`).
pub fn connect() -> String {
  let sta_cfg = [
    to_dyn(#(atom.create("ssid"), secrets.wifi_ssid)),
    to_dyn(#(atom.create("psk"), secrets.wifi_pass)),
  ]
  let res = wait_for_sta(sta_cfg)
  // wait_for_sta returns {ok, {{A, B, C, D}, Netmask, Gateway}}
  let net_info = erl_element(2, res)
  let ip_tuple = erl_element(1, net_info)
  let a = dynamic_to_int(erl_element(1, ip_tuple))
  let b = dynamic_to_int(erl_element(2, ip_tuple))
  let c = dynamic_to_int(erl_element(3, ip_tuple))
  let d = dynamic_to_int(erl_element(4, ip_tuple))
  int.to_string(a)
  <> "."
  <> int.to_string(b)
  <> "."
  <> int.to_string(c)
  <> "."
  <> int.to_string(d)
}

/// Performs a plain HTTP/1.0 GET request on port 80 and returns the raw HTTP response.
/// `host` must be a bare DNS hostname (e.g., "https://open-meteo.com"), without a URL scheme.
pub fn http_get(host: String, raw_request: String) -> Result(String, String) {
  let opts = [
    to_dyn(atom.create("binary")),
    to_dyn(#(atom.create("active"), True)),
  ]
  case unwrap_ok(tcp_connect(charlist(host), 80, opts)) {
    Ok(sock) -> {
      let _ = tcp_send(sock, <<raw_request:utf8>>)
      let raw = recv_active("")
      let _ = tcp_close(sock)
      Ok(raw)
    }
    Error(reason) -> {
      io.println("HTTP TCP connect error (" <> host <> "): " <> reason)
      Error(reason)
    }
  }
}

/// Collects `{tcp, Sock, Data}` chunks until `{tcp_closed, Sock}` or a 5-second timeout.
fn recv_active(acc: String) -> String {
  let sel =
    process.new_selector()
    |> process.select_record(atom.create("tcp"), 2, fn(msg) {
      Ok(to_string_bytes(erl_element(3, msg)))
    })
    |> process.select_record(atom.create("tcp_closed"), 1, fn(_) {
      Error("closed")
    })
    |> process.select_record(atom.create("tcp_error"), 2, fn(_) {
      Error("tcp_error")
    })

  case process.selector_receive(sel, 5000) {
    Ok(Ok(chunk)) -> recv_active(acc <> chunk)
    Ok(Error(_)) -> acc
    Error(_) -> {
      io.println("HTTP recv timeout")
      acc
    }
  }
}

/// Starts the Port 80 relay control web server.
/// Uses a 1000ms accept timeout so idle periods trigger `on_tick(relays)` once per second
/// for clock/display updates without blocking incoming HTTP requests.
pub fn start_http_server(
  on_relay_change: fn(Int) -> Nil,
  on_tick: fn(Int) -> Nil,
) {
  let listen_res =
    tcp_listen(80, [
      to_dyn(atom.create("binary")),
      to_dyn(#(atom.create("packet"), atom.create("raw"))),
      to_dyn(#(atom.create("active"), False)),
      to_dyn(#(atom.create("reuseaddr"), True)),
    ])
  let listen_sock = erl_element(2, listen_res)
  http_loop(listen_sock, 0, on_relay_change, on_tick)
}

fn http_loop(
  listen_sock: Dynamic,
  relays: Int,
  on_relay_change: fn(Int) -> Nil,
  on_tick: fn(Int) -> Nil,
) {
  let next_relays = case unwrap_ok(tcp_accept(listen_sock, 1000)) {
    Ok(client) -> {
      let active_relays = case unwrap_ok(tcp_recv(client, 0)) {
        Ok(data) -> {
          let req_str = to_string_bytes(data)
          let toggled = handle_toggle(req_str, relays)
          case toggled != relays {
            True -> on_relay_change(toggled)
            False -> Nil
          }
          toggled
        }
        Error(_) -> relays
      }

      let html = build_html(active_relays)
      let response =
        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\nContent-Length: "
        <> int.to_string(string.byte_size(html))
        <> "\r\n\r\n"
        <> html

      let _ = tcp_send(client, <<response:utf8>>)
      let _ = tcp_close(client)
      active_relays
    }
    Error(_) -> {
      on_tick(relays)
      relays
    }
  }

  http_loop(listen_sock, next_relays, on_relay_change, on_tick)
}

/// Safely converts Erlang `{ok, Val} | {error, Reason}` tuples into Gleam `Result`.
/// Public so `gleeunit` can verify tuple/atom edge cases on the host.
pub fn unwrap_ok(val: Dynamic) -> Result(Dynamic, String) {
  case is_tuple(val) {
    False -> Error("non_tuple")
    True -> {
      let tag = erl_element(1, val)
      case tag == to_dyn(atom.create("ok")) {
        True -> Ok(erl_element(2, val))
        False -> {
          let reason = erl_element(2, val)
          case is_atom(reason) {
            True -> Error(atom_to_string(reason))
            False -> Error("unknown_error")
          }
        }
      }
    }
  }
}

/// Pure HTTP route toggle handler (exposed for `gleeunit` testing).
pub fn handle_toggle(req: String, relays: Int) -> Int {
  case string.contains(req, "GET /toggle/0 ") {
    True -> int.bitwise_exclusive_or(relays, 1)
    False ->
      case string.contains(req, "GET /toggle/1 ") {
        True -> int.bitwise_exclusive_or(relays, 2)
        False ->
          case string.contains(req, "GET /toggle/2 ") {
            True -> int.bitwise_exclusive_or(relays, 4)
            False ->
              case string.contains(req, "GET /toggle/3 ") {
                True -> int.bitwise_exclusive_or(relays, 8)
                False ->
                  case string.contains(req, "GET /toggle/4 ") {
                    True -> int.bitwise_exclusive_or(relays, 16)
                    False ->
                      case string.contains(req, "GET /toggle/5 ") {
                        True -> int.bitwise_exclusive_or(relays, 32)
                        False -> relays
                      }
                  }
              }
          }
      }
  }
}

fn build_html(relays: Int) -> String {
  "<!DOCTYPE html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>"
  <> "<style>body{font-family:sans-serif;background:#111;color:#eee;text-align:center;padding:16px}"
  <> ".grid{display:grid;grid-template-columns:1fr 1fr;gap:12px;max-width:400px;margin:auto}"
  <> "a{display:block;padding:24px;border-radius:10px;text-decoration:none;color:#fff;font-size:20px;font-weight:bold}"
  <> ".on{background:#16a34a}.off{background:#374151}</style></head><body>"
  <> "<h2>KC868-A6 Relays</h2><div class='grid'>"
  <> relay_btn(0, "Relay 1", relays)
  <> relay_btn(1, "Relay 2", relays)
  <> relay_btn(2, "Relay 3", relays)
  <> relay_btn(3, "Relay 4", relays)
  <> relay_btn(4, "Relay 5", relays)
  <> relay_btn(5, "Relay 6", relays)
  <> "</div></body></html>"
}

fn relay_btn(idx: Int, label: String, relays: Int) -> String {
  let bit = int.bitwise_shift_left(1, idx)
  let is_on = int.bitwise_and(relays, bit) != 0
  let cls = case is_on {
    True -> "on"
    False -> "off"
  }
  let state_txt = case is_on {
    True -> "ON"
    False -> "OFF"
  }
  "<a class='"
  <> cls
  <> "' href='/toggle/"
  <> int.to_string(idx)
  <> "'>"
  <> label
  <> "<br>"
  <> state_txt
  <> "</a>"
}
