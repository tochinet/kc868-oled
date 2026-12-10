import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleam/erlang/port.{type Port}
import gleam/list
import weather_icons.{type IconKind}

pub type ScreenModel {
  ScreenModel(
    banner: String,
    icon: IconKind,
    line1: String,
    line2: String,
    line3: String,
  )
}

@external(erlang, "erlang", "open_port")
fn open_port(name: Dynamic, settings: List(Dynamic)) -> Port

@external(erlang, "port", "call")
fn port_call(dest: Port, msg: Dynamic) -> Dynamic

@external(erlang, "erlang", "binary_to_list")
fn charlist(s: String) -> Dynamic

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

pub fn open(i2c_bus: Port) -> Port {
  let spawn = #(atom.create("spawn"), charlist("display"))
  let opts = [
    to_dyn(#(atom.create("compatible"), charlist("solomon-systech,ssd1306"))),
    to_dyn(#(atom.create("i2c_host"), i2c_bus)),
  ]
  open_port(to_dyn(spawn), opts)
}

pub fn draw(display: Port, model: ScreenModel) {
  let top = clipped_text(0, 0, 128, model.banner)
  let r1 = clipped_text(28, 16, 100, model.line1)
  let r2 = clipped_text(28, 32, 100, model.line2)
  let r3 = clipped_text(28, 48, 100, model.line3)
  let bg = to_dyn(#(atom.create("rect"), 0, 0, 128, 64, 0x000000))

  // Icon flush-left at X=0, Y=24 (24x24px)
  let items =
    list.append(weather_icons.atomgl_icon(0, 24, model.icon), [
      top,
      r1,
      r2,
      r3,
      bg,
    ])

  let _ = port_call(display, to_dyn(#(atom.create("update"), items)))
  Nil
}

@external(erlang, "erlang", "byte_size")
fn byte_len(b: BitArray) -> Int

fn clipped_text(x: Int, y: Int, max_width_px: Int, txt: String) -> Dynamic {
  let max_chars = max_width_px / 8
  let bits = <<txt:utf8>>
  let safe_bits = case byte_len(bits) > max_chars {
    True ->
      case bits {
        <<prefix:bytes-size(max_chars), _:bits>> -> prefix
        _ -> bits
      }
    False -> bits
  }
  to_dyn(#(
    atom.create("text"),
    x,
    y,
    atom.create("default16px"),
    0xFFFFFF,
    0x000000,
    safe_bits,
  ))
}
