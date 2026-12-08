import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
//import gleam/erlang/port.{type Port}
import gleam/int
//import gleam/io
import gleam/string
import weather.{type Forecast}
import secrets

@external(erlang, "network", "wait_for_sta")
fn net_start(config: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "listen")
fn tcp_listen(port: Int, opts: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "connect")
fn tcp_connect(host: Dynamic, port: Int, opts: List(Dynamic)) -> Dynamic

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

/// Fetches Open-Meteo over plain HTTP (port 80)
pub fn fetch_weather() -> Result(weather.Forecast, String) {
  let opts = [
    to_dyn(atom.create("binary")),
    to_dyn(#(atom.create("packet"), atom.create("raw"))),
    to_dyn(#(atom.create("active"), False)),
  ]
  let conn_res = tcp_connect(charlist("https://open-meteo.com"), 80, opts)
  case is_tuple(conn_res) {
    True -> {
      let sock = erl_element(2, conn_res)
      let req = weather.build_http_request(secrets.latitude, secrets.longitude)
      let _ = tcp_send(sock, <<req:utf8>>)
      let raw = recv_all(sock, "")
      let _ = tcp_close(sock)
      weather.parse_response(raw)
    }
    False -> Error("tcp connect failed")
  }
}

fn recv_all(sock: Dynamic, acc: String) -> String {
  let res = tcp_recv(sock, 0)
  case is_tuple(res) {
    True -> {
      let chunk = parse_req(erl_element(2, res))
      recv_all(sock, acc <> chunk)
    }
    False -> acc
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
  mask: Int,
  on_change: fn(Int) -> Nil,
  on_tick : fn(String, Int) -> Nil
) {
  let accept_res = tcp_accept(listen_sock, 1000)
  let new_mask = case is_tuple(accept_res) {
    True -> {
      let client = erl_element(2, accept_res)
      let req_res = tcp_recv(client, 0)
      let updated = case is_tuple(req_res) {
        True -> {
          let req_str = parse_req(erl_element(2, req_res))
          let next = handle_toggle(req_str, mask)
          case next != mask {
            True -> on_change(next)   // Calls back into kc868_oled!
            False -> Nil
          }
          next
        }
        False -> mask
      }
      let html = build_html(updated)
      let response =
        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\nContent-Length: "    
        <> int.to_string(string.byte_size(html))
        <> "\r\n\r\n"
        <> html

      let _ = tcp_send(client, <<response:utf8>>)
      let _ = tcp_close(client)
      updated
    }
    False -> {
      // Timeout every 1s -> emit CET (+1) local HH:MM time
      on_tick(weather.format_hhmm(universaltime(), 1), mask)
      mask
    }
  }
  http_loop (listen_sock, new_mask, on_change, on_tick)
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


