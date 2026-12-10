import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleeunit
import gleeunit/should
import kc868_oled.{DashboardState}
import weather.{Forecast}
import weather_icons.{Rain}
import wifi

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

pub fn main() {
  gleeunit.main()
}

pub fn handle_toggle_test() {
  wifi.handle_toggle("GET /toggle/0 HTTP/1.1", 0)
  |> should.equal(1)

  wifi.handle_toggle("GET /toggle/5 HTTP/1.1", 1)
  |> should.equal(33)

  wifi.handle_toggle("GET /toggle/0 HTTP/1.1", 33)
  |> should.equal(32)

  wifi.handle_toggle("GET / HTTP/1.1", 32)
  |> should.equal(32)
}

pub fn unwrap_ok_test() {
  let ok_tup = to_dyn(#(atom.create("ok"), 42))
  wifi.unwrap_ok(ok_tup) |> should.equal(Ok(to_dyn(42)))

  let err_tup = to_dyn(#(atom.create("error"), atom.create("nxdomain")))
  wifi.unwrap_ok(err_tup) |> should.equal(Error("nxdomain"))

  let timeout_tup = to_dyn(#(atom.create("error"), atom.create("timeout")))
  wifi.unwrap_ok(timeout_tup) |> should.equal(Error("timeout"))

  let bare_atom = to_dyn(atom.create("error"))
  wifi.unwrap_ok(bare_atom) |> should.equal(Error("non_tuple"))
}

pub fn format_relays_bar_test() {
  kc868_oled.format_relays_bar(0) |> should.equal("R:------")
  kc868_oled.format_relays_bar(1) |> should.equal("R:1-----")
  kc868_oled.format_relays_bar(5) |> should.equal("R:1-3---")
  kc868_oled.format_relays_bar(63) |> should.equal("R:123456")
}

pub fn dashboard_banner_alternation_and_tick_test() {
  let fc =
    Forecast(
      weather_code: 51,
      temp_min_tenths: -12,
      temp_max_tenths: 15,
      sunshine_tenths: 23,
      current_hhmm: "21:16",
    )

  let st0 =
    DashboardState(
      ip: "192.168.1.48",
      hhmm: "21:16",
      relays: 5,
      forecast: Ok(fc),
      tick_sec: 0,
    )

  // Ticks 0..3 show IP address on top banner
  let model0 = kc868_oled.build_screen_model(st0)
  model0.banner |> should.equal("192.168.1.48")
  model0.icon |> should.equal(Rain)
  model0.line1 |> should.equal("-1.2/1.5C")
  model0.line2 |> should.equal("Sun:2.3h")
  model0.line3 |> should.equal("R:1-3---")

  // Tick 4 switches top banner to `HH:MM Min/MaxC`
  let st4 = DashboardState(..st0, tick_sec: 4)
  let model4 = kc868_oled.build_screen_model(st4)
  model4.banner |> should.equal("21:16 -1.2/1.5C")

  // Tick 59 -> 60 advances clock by 1 minute ("21:16" -> "21:17")
  let st59 = DashboardState(..st0, tick_sec: 59)
  let #(st60, refresh60) = kc868_oled.step_tick(st59, 5)
  st60.hhmm |> should.equal("21:17")
  refresh60 |> should.equal(False)

  // Tick 1799 -> 1800 triggers 30-minute weather refresh
  let st1799 = DashboardState(..st0, tick_sec: 1799)
  let #(_, refresh1800) = kc868_oled.step_tick(st1799, 5)
  refresh1800 |> should.equal(True)
}
