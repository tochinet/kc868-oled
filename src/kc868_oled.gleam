import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleam/erlang/port.{type Port}
import gleam/int
import gleam/io
import gleam/string
import secrets      // WiFi credentials

// --- FFI Bridge to AtomVM ---
@external(erlang, "erlang", "open_port")
fn open_port(name: Dynamic, settings: List(Dynamic)) -> Port

@external(erlang, "port", "call")
fn port_call(dest: Port, msg: Dynamic) -> Dynamic

@external(erlang, "erlang", "binary_to_list")
fn charlist(s: String) -> Dynamic

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

@external(erlang, "network", "wait_for_sta")
fn net_start(config: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "listen")
fn tcp_listen(port: Int, opts: List(Dynamic)) -> Dynamic

@external(erlang, "gen_tcp", "accept")
fn tcp_accept(listen_sock: Dynamic) -> Dynamic

@external(erlang, "gen_tcp", "recv")
fn tcp_recv(sock: Dynamic, len: Int) -> Dynamic

@external(erlang, "gen_tcp", "send")
fn tcp_send(sock: Dynamic, data: BitArray) -> Dynamic

@external(erlang, "gen_tcp", "close")
fn tcp_close(sock: Dynamic) -> Dynamic

@external(erlang, "erlang", "universaltime")
fn universaltime() -> #(#(Int, Int, Int), #(Int, Int, Int))

@external(erlang, "erlang", "element")
fn erl_element(index: Int, tuple: Dynamic) -> Dynamic

@external(erlang, "erlang", "is_tuple")
fn is_tuple(val: Dynamic) -> Bool

// --- Main Entrypoint ---
pub fn start() {
  io.println("Booting KC868-A6 6-Relay Web Server...")
  let i2c_bus = open_i2c()
  let display = open_oled(i2c_bus)

  // Turn all 6 relays OFF at boot (active-low: 0xFF = all OFF)
  i2c_write(i2c_bus, 0x24, <<0xFF>>)
  draw_oled(display, "Connecting WiFi...", 0)

  // Start Wi-Fi Station (replace with your Wi-Fi name and password)
  let ip_str = connect_wifi(secrets.wifi_ssid, secrets.wifi_pass)
  io.println("Connected! Open http://" <> ip_str)
  draw_oled(display, ip_str, 0)

  // Start HTTP server on Port 80
  let listen_res =
    tcp_listen(80, [
      to_dyn(atom.create("binary")),
      to_dyn(#(atom.create("packet"), atom.create("raw"))),
      to_dyn(#(atom.create("active"), False)),
      to_dyn(#(atom.create("reuseaddr"), True)),
    ])
  let listen_sock = erl_element(2, listen_res)

  http_loop(listen_sock, i2c_bus, display, 0)
}

// --- HTTP Accept & Control Loop ---
fn http_loop(listen_sock: Dynamic, i2c_bus: Port, display: Port, mask: Int) {
  let accept_res = tcp_accept(listen_sock)
  let client = erl_element(2, accept_res)

  let req_res = tcp_recv(client, 0)
  let new_mask = case is_tuple(req_res) {
    True -> {
      let req_str = parse_req(erl_element(2, req_res))
      let updated = handle_toggle(req_str, mask)
      case updated != mask {
        True -> {
          // PCF8574 is active-low: 0xFF minus bitmask sets relays 1..6
          let hw_byte = 0xFF - updated
          i2c_write(i2c_bus, 0x24, <<hw_byte>>)
          draw_oled(display, "Port 80 Ready", updated)
        }
        False -> Nil
      }
      updated
    }
    False -> mask
  }

  let html = build_html(new_mask)
  let response =
    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\nContent-Length: "
    <> int.to_string(string.byte_size(html))
    <> "\r\n\r\n"
    <> html

  let _ = tcp_send(client, <<response:utf8>>)
  let _ = tcp_close(client)

  http_loop(listen_sock, i2c_bus, display, new_mask)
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
fn connect_wifi(ssid: String, pass: String) -> String {
  let sta_cfg =
    [
      to_dyn(#(atom.create("ssid"), ssid)),
      to_dyn(#(atom.create("psk"), pass)),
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

@external(erlang, "gleam_stdlib", "identity")
fn dynamic_to_int(val: Dynamic) -> Int

@external(erlang, "gleam_stdlib", "identity")
fn parse_req(val: Dynamic) -> String

fn i2c_write(bus: Port, addr: Int, data: BitArray) {
  let msg = #(atom.create("write_bytes"), addr, data)
  let _ = port_call(bus, to_dyn(msg))
  Nil
}

fn open_i2c() -> Port {
  let spawn = #(atom.create("spawn"), charlist("i2c"))
  let opts = [
    to_dyn(#(atom.create("sda"), 4)),
    to_dyn(#(atom.create("scl"), 15)),
    to_dyn(#(atom.create("clock_speed_hz"), 100_000)),
  ]
  open_port(to_dyn(spawn), opts)
}

fn open_oled(i2c_bus: Port) -> Port {
  let spawn = #(atom.create("spawn"), charlist("display"))
  let opts = [
    to_dyn(#(atom.create("compatible"), charlist("solomon-systech,ssd1306"))),
    to_dyn(#(atom.create("i2c_host"), i2c_bus)),
  ]
  open_port(to_dyn(spawn), opts)
}

fn draw_oled(display: Port, top_line: String, mask: Int) {
  let bg = #(atom.create("rect"), 0, 0, 128, 64, 0x000000)
  let line1 = #(
    atom.create("text"),
    4,
    8,
    atom.create("default16px"),
    0xFFFFFF,
    0x000000,
    <<top_line:utf8>>,
  )
  let status_str =
    "R:"
    <> bit_char(mask, 0)
    <> bit_char(mask, 1)
    <> bit_char(mask, 2)
    <> bit_char(mask, 3)
    <> bit_char(mask, 4)
    <> bit_char(mask, 5)
  let line2 = #(
    atom.create("text"),
    4,
    36,
    atom.create("default16px"),
    0xFFFFFF,
    0x000000,
    <<status_str:utf8>>,
  )
  let msg =
    #(atom.create("update"), [to_dyn(line2), to_dyn(line1), to_dyn(bg)])
  let _ = port_call(display, to_dyn(msg))
  Nil
}

fn bit_char(mask: Int, idx: Int) -> String {
  case int.bitwise_and(mask, int.bitwise_shift_left(1, idx)) != 0 {
    True -> "1"
    False -> "0"
  }
}
