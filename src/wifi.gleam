import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
//import gleam/erlang/port.{type Port}
import gleam/int
import gleam/io
import gleam/string
import weather
import secrets
import gleam/erlang/process

@external(erlang, "network", "wait_for_sta")
fn net_start(config: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "listen")
fn tcp_listen(port: Int, opts: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "connect")
fn tcp_connect(host: Dynamic, port: Int, opts: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "accept")
fn tcp_accept(listen_sock: Dynamic) -> Dynamic

@external(erlang, "gen_tcp", "recv")
fn tcp_recv_timeout(sock: Dynamic, len: Int, timeout_ms: Int) -> Dynamic

@external(erlang, "gen_tcp", "send")
fn tcp_send(sock: Dynamic, data: BitArray) -> Dynamic

@external(erlang, "gen_tcp", "close")
fn tcp_close(sock: Dynamic) -> Dynamic

@external(erlang, "erlang", "binary_to_list")
fn charlist(s: String) -> Dynamic

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

@external(erlang, "erlang", "universaltime")
fn universaltime() -> #(#(Int, Int, Int), #(Int, Int, Int))

@external(erlang, "erlang", "element")
fn erl_element(index: Int, tuple: Dynamic) -> Dynamic

@external(erlang, "erlang", "is_tuple")
fn is_tuple(val: Dynamic) -> Bool

@external(erlang, "gleam_stdlib", "identity")
fn dynamic_to_int(val: Dynamic) -> Int

@external(erlang, "gleam_stdlib", "identity")
fn parse_req(val: Dynamic) -> String

@external(erlang, "erlang", "is_atom")
fn is_atom(val: Dynamic) -> Bool

@external(erlang, "erlang", "atom_to_binary")
fn atom_to_string(val: Dynamic) -> String

@external(erlang, "io", "format")
fn erl_format(fmt: Dynamic, args: List(Dynamic)) -> Dynamic

fn log_dyn(label: String, val: Dynamic) {
  io.println(label)
  let _ = erl_format(charlist("~p~n"), [val])
  Nil
}

/// Safely converts Erlang {ok, Val} | {error, Reason} into Gleam Result(Dynamic, String)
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

/// Fetches Open-Meteo over plain HTTP (port 80)
pub fn fetch_weather() -> Result(weather.Forecast, String) {
  let opts = [
    to_dyn(atom.create("binary")),
    to_dyn(#(atom.create("active"), False)),
  ]
  case unwrap_ok(tcp_connect(charlist(weather.api_host), 80, opts)) {
    Ok(sock) -> {
      io.println("1. TCP connected, sending GET...")
      let req = weather.build_http_request(secrets.latitude, secrets.longitude)
      let _ = tcp_send(sock, <<req:utf8>>)
//      log_dyn("send_res: ",send_res)
      io.println("2. Receiving HTTP body...")
      let raw = recv_all(sock, "")
      io.println("3. Received bytes: " <> int.to_string(string.byte_size(raw)))
      let _ = tcp_close(sock)
      io.println("4. Parsing response...")
      let parsed = weather.parse_response(raw)
      io.println("5. Parse finished!")
      case parsed {
        Ok(fc) -> Ok(fc)
        Error(err) -> {
          io.println("Weather parse error: " <> err)
          Error(err)
        }
      }
    }
    Error(reason) -> {
      io.println("Weather TCP connect error: " <> reason)
      Error(reason)
    }
  }
}

@external(erlang, "erlang", "iolist_to_binary")
fn to_string_bytes(val: Dynamic) -> String


fn recv_active(sock: Dynamic, acc: String) -> String {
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
    Ok(Ok(chunk)) -> recv_active(sock, acc <> chunk)
    Ok(Error(reason)) -> {
      io.println("recv done: " <> reason)
      acc
    }
    Error(_) -> {
      io.println("recv done: timeout")
      acc
    }
  }
}

fn recv_all(sock: Dynamic, acc: String) -> String { 
  case unwrap_ok(tcp_recv_timeout(sock, 0, 5000)) {
    Ok(data) -> recv_all(sock, acc <> to_string_bytes(data))
    Error(reason) -> {
      io.println("recv done: " <> reason)
      acc
    }
 }
}

// --- HTTP Accept & Control Loop ---
pub fn start_http_server(
  on_change: fn(Int) -> Nil,
  on_tick: fn(String, Int) -> Nil ) {
  let listen_res =
    tcp_listen(80, [
      to_dyn(atom.create("binary")),
      to_dyn(#(atom.create("packet"), atom.create("raw"))),
      to_dyn(#(atom.create("active"), False)),
      to_dyn(#(atom.create("reuseaddr"), True)),
    ])
  let listen_sock = erl_element(2, listen_res)
  http_loop(listen_sock, 0, on_change, on_tick)
}

/// Reads the SNTP-synced clock and returns "HH:MM" (offset_hours: 1 for CET, 2 for CEST)
pub fn local_time_hhmm(offset_hours: Int) -> String {
  weather.format_hhmm(universaltime(), offset_hours)
}

fn http_loop(
  listen_sock: Dynamic,
  relays: Int,
  on_change: fn(Int) -> Nil,
  on_tick : fn(String, Int) -> Nil
) {
  let next_relays = case unwrap_ok(tcp_accept(listen_sock)) {
    Ok(client) -> {
      let active_relays = case unwrap_ok(tcp_recv_timeout(client, 0, 5000)) {
        Ok(data) -> {
          let req_str = parse_req(data)
          let toggled_relays = handle_toggle(req_str, relays)
          case toggled_relays != relays {
            True -> on_change(toggled_relays) // Calls back into kc868_oled!
            False -> Nil
          }
          toggled_relays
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
      // Timeout every 1s -> emit CET (+1) local HH:MM time
      on_tick(weather.format_hhmm(universaltime(), 1), relays)
      relays
    }
  }
  http_loop (listen_sock, next_relays, on_change, on_tick)
}

pub fn handle_toggle(req: String, mask: Int) -> Int {
  case string.contains(req, "GET /toggle/0 ") {
    True -> int.bitwise_exclusive_or(mask, 1)
    False ->
      case string.contains(req, "GET /toggle/1 ") {
        True -> int.bitwise_exclusive_or(mask, 2)
        False ->
          case string.contains(req, "GET /toggle/2 ") {
            True -> int.bitwise_exclusive_or(mask, 4)
            False ->
              case string.contains(req, "GET /toggle/3 ") {
                True -> int.bitwise_exclusive_or(mask, 8)
                False ->
                  case string.contains(req, "GET /toggle/4 ") {
                    True -> int.bitwise_exclusive_or(mask, 16)
                    False ->
                      case string.contains(req, "GET /toggle/5 ") {
                        True -> int.bitwise_exclusive_or(mask, 32)
                        False -> mask
                      }
                  }
              }
          }
      }
  }
}

// --- HTML UI Builder (6 Mobile-Friendly Buttons) ---
fn build_html(mask: Int) -> String {
  "<!DOCTYPE html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>"
  <> "<style>body{font-family:sans-serif;background:#111;color:#eee;text-align:center;padding:16px}"
  <> ".grid{display:grid;grid-template-columns:1fr 1fr;gap:12px;max-width:400px;margin:auto}"
  <> "a{display:block;padding:24px;border-radius:10px;text-decoration:none;color:#fff;font-size:20px;font-weight:bold}"
  <> ".on{background:#16a34a}.off{background:#374151}</style></head><body>"
  <> "<h2>KC868-A6 Relays</h2><div class='grid'>"
  <> relay_btn(0, "Relay 1", mask)
  <> relay_btn(1, "Relay 2", mask)
  <> relay_btn(2, "Relay 3", mask)
  <> relay_btn(3, "Relay 4", mask)
  <> relay_btn(4, "Relay 5", mask)
  <> relay_btn(5, "Relay 6", mask)
  <> "</div></body></html>"
}

fn relay_btn(idx: Int, label: String, mask: Int) -> String {
  let bit = int.bitwise_shift_left(1, idx)
  let is_on = int.bitwise_and(mask, bit) != 0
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

// --- Wi-Fi & Hardware Helpers ---
pub fn connect() -> String {
  let sta_cfg =
    [
      to_dyn(#(atom.create("ssid"), secrets.wifi_ssid)),
      to_dyn(#(atom.create("psk"), secrets.wifi_pass)),
    ]
  let res = net_start(sta_cfg)
  // network:start returns {ok, {Ip, Netmask, Gateway}} where Ip = {A, B, C, D}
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


