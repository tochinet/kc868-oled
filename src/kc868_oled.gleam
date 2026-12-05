import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleam/erlang/port.{type Port}
import gleam/int
import gleam/io
//import gleam/string
import wifi

// --- FFI Bridge to AtomVM ---
@external(erlang, "erlang", "open_port")
fn open_port(name: Dynamic, settings: List(Dynamic)) -> Port

@external(erlang, "port", "call")
fn port_call(dest: Port, msg: Dynamic) -> Dynamic

@external(erlang, "erlang", "binary_to_list")
fn charlist(s: String) -> Dynamic

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

//@external(erlang, "erlang", "universaltime")
//fn universaltime() -> #(#(Int, Int, Int), #(Int, Int, Int))

//@external(erlang, "erlang", "element")
//fn erl_element(index: Int, tuple: Dynamic) -> Dynamic

//@external(erlang, "erlang", "is_tuple")
//fn is_tuple(val: Dynamic) -> Bool

// --- Main Entrypoint ---
pub fn start() {
  io.println("Booting KC868-A6 6-Relay Web Server...")
  let i2c_bus = open_i2c()
  let display = open_oled(i2c_bus)

  // Turn all 6 relays OFF at boot (active-low: 0xFF = all OFF)
  i2c_write(i2c_bus, 0x24, <<0xFF>>)
  draw_oled(display, "Connecting WiFi...", 0)

  // Start Wi-Fi Station (Wi-Fi name and password in secrets)
  let ip_str = wifi.connect()
  io.println("WiFi Connected! Open http://" <> ip_str)
  draw_oled(display, ip_str, 0)

  // Start HTTP server on Port 80
wifi.start_http_server(fn(updated) {
    let hw_byte = 0xFF - updated
    i2c_write(i2c_bus, 0x24, <<hw_byte>>)
    draw_oled(display, "Port 80 Ready", updated)
    Nil
  })
}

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
