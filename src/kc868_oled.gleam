//// Top-level coordinator for the KinCony KC868-A6 (ESP32-D0WD-V3).
////
//// Design notes:
//// - Hardware responsibilities are split cleanly across modules:
////     * `oled.gleam`    -> AtomGL SSD1306 rendering (`ScreenModel` -> display list)
////     * `wifi.gleam`    -> Wi-Fi STA connection, generic HTTP GET, Port 80 relay web UI
////     * `weather.gleam` -> Open-Meteo domain client, bit-syntax parser, local HH:MM clock
////     * `kc868_oled.gleam` (this file) -> PCF8574 I2C relay control + pure dashboard state machine
//// - Because `wifi.start_http_server` drives a 1-second `on_tick(relays)` callback,
////   `DashboardState` tracks seconds without needing SNTP or mutable variables:
////     * Every 4 seconds: alternates the top 16-char banner between IP address and `HH:MM Min/MaxC`
////     * Every 60 seconds: advances `HH:MM` via `weather.tick_minute/1`
////     * Every 1800 seconds (30 min): refreshes the Open-Meteo forecast over HTTP

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleam/erlang/port.{type Port}
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/io
import oled.{type ScreenModel, ScreenModel}
import weather.{type Forecast}
import weather_icons.{Cloud}
import wifi

// --- Private I2C FFI (PCF8574 @ 0x24 & SSD1306 Bus @ SDA=4, SCL=15) ---

@external(erlang, "erlang", "open_port")
fn open_port(name: Dynamic, settings: List(Dynamic)) -> Port

@external(erlang, "port", "call")
fn port_call(dest: Port, msg: Dynamic) -> Dynamic

@external(erlang, "erlang", "binary_to_list")
fn charlist(s: String) -> Dynamic

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

// --- Pure Dashboard State (Tested on Linux Mint via `gleeunit`) ---

pub type DashboardState {
  DashboardState(
    ip: String,
    hhmm: String,
    relays: Int,
    forecast: Result(Forecast, String),
    tick_sec: Int,
  )
}

/// Advances the 1-second dashboard state:
/// - Increments `tick_sec`
/// - Advances `hhmm` every 60 seconds
/// - Requests a weather refresh every 1800 seconds (returns `#(next_state, should_fetch_weather)`)
pub fn step_tick(
  state: DashboardState,
  current_relays: Int,
) -> #(DashboardState, Bool) {
  let next_tick = state.tick_sec + 1
  let next_hhmm = case next_tick % 60 == 0 {
    True -> weather.tick_minute(state.hhmm)
    False -> state.hhmm
  }
  let should_refresh = next_tick % 1800 == 0
  let next_state =
    DashboardState(
      ..state,
      hhmm: next_hhmm,
      relays: current_relays,
      tick_sec: next_tick,
    )
  #(next_state, should_refresh)
}

/// Projects `DashboardState` into a bounded `oled.ScreenModel` for the 128x64 display.
/// Top banner alternates every 4 seconds between IP address and `HH:MM Min/MaxC`.
pub fn build_screen_model(state: DashboardState) -> ScreenModel {
  let show_weather_banner = { state.tick_sec / 4 } % 2 == 1

  case state.forecast {
    Ok(fc) -> {
      let temp_range =
        weather.format_tenths(fc.temp_min_tenths)
        <> "/"
        <> weather.format_tenths(fc.temp_max_tenths)
        <> "C"

      let banner = case show_weather_banner {
        True -> state.hhmm <> " " <> temp_range
        False -> state.ip
      }

      ScreenModel(
        banner: banner,
        icon: weather_icons.code_to_icon(fc.weather_code),
        line1: temp_range,
        line2: "Sun:" <> weather.format_tenths(fc.sunshine_tenths) <> "h",
        line3: format_relays_bar(state.relays),
      )
    }
    Error(err) ->
      ScreenModel(
        banner: state.ip,
        icon: Cloud,
        line1: err,
        line2: "Sun:--.-h",
        line3: format_relays_bar(state.relays),
      )
  }
}

/// Formats the 6-bit relay mask into an 8-char visual slot bar (e.g., `R:1-3---`).
pub fn format_relays_bar(relays: Int) -> String {
  "R:"
  <> relay_slot(relays, 0, "1")
  <> relay_slot(relays, 1, "2")
  <> relay_slot(relays, 2, "3")
  <> relay_slot(relays, 3, "4")
  <> relay_slot(relays, 4, "5")
  <> relay_slot(relays, 5, "6")
}

fn relay_slot(relays: Int, idx: Int, label: String) -> String {
  let bit = int.bitwise_shift_left(1, idx)
  case int.bitwise_and(relays, bit) != 0 {
    True -> label
    False -> "-"
  }
}

// --- Hardware Entrypoint (AtomVM on KC868-A6) ---

pub fn start() {
  io.println("Booting KC868-A6 Controller...")
  let i2c_bus = open_i2c()
  let display = oled.open(i2c_bus)

  // PCF8574 relays are active-low: 0xFF sets all 6 relays OFF at boot
  set_pcf8574_relays(i2c_bus, 0)

  let boot_state =
    DashboardState(
      ip: "WiFi...",
      hhmm: "--:--",
      relays: 0,
      forecast: Error("Connecting"),
      tick_sec: 0,
    )
  oled.draw(display, build_screen_model(boot_state))

  let ip_str = wifi.connect()
  io.println("WiFi Connected! Open http://" <> ip_str)

  let initial_fc = weather.fetch()
  let initial_hhmm = case initial_fc {
    Ok(fc) -> {
      io.println(
        "Weather OK ("
        <> fc.current_hhmm
        <> "): "
        <> weather.format_tenths(fc.temp_min_tenths)
        <> "/"
        <> weather.format_tenths(fc.temp_max_tenths)
        <> "C, Sun "
        <> weather.format_tenths(fc.sunshine_tenths)
        <> "h",
      )
      fc.current_hhmm
    }
    Error(err) -> {
      io.println("Weather fetch failed: " <> err)
      "--:--"
    }
  }

  let live_state =
    DashboardState(
      ip: ip_str,
      hhmm: initial_hhmm,
      relays: 0,
      forecast: initial_fc,
      tick_sec: 0,
    )
  oled.draw(display, build_screen_model(live_state))

  // Store latest `DashboardState` in a tiny local state-holder process so both
  // `on_relay_change` (instant HTTP toggle) and `on_tick` (1s timer) stay synchronized
  // without leaking mutable state into `wifi.gleam`.
  let state_subj = start_state_holder(live_state)

  let on_relay_change = fn(updated_relays: Int) {
    set_pcf8574_relays(i2c_bus, updated_relays)
    let st = update_holder_relays(state_subj, updated_relays)
    oled.draw(display, build_screen_model(st))
  }

  let on_tick = fn(current_relays: Int) {
    let #(st, should_refresh) = tick_holder(state_subj, current_relays)
    let final_st = case should_refresh {
      True -> {
        let fresh_fc = weather.fetch()
        let fresh_hhmm = case fresh_fc {
          Ok(fc) -> fc.current_hhmm
          Error(_) -> st.hhmm
        }
        replace_holder_weather(state_subj, fresh_fc, fresh_hhmm)
      }
      False -> st
    }
    // Redraw only when minute ticks or banner alternates (every 4 seconds)
    case final_st.tick_sec % 4 == 0 || final_st.tick_sec % 60 == 0 {
      True -> oled.draw(display, build_screen_model(final_st))
      False -> Nil
    }
  }

  wifi.start_http_server(on_relay_change, on_tick)
}

// --- Lightweight Local State Process (Keeps `wifi.gleam` Agnostic of DashboardState) ---

type HolderMsg {
  SetRelays(relays: Int, reply: Subject(DashboardState))
  Tick(relays: Int, reply: Subject(#(DashboardState, Bool)))
  SetWeather(
    fc: Result(Forecast, String),
    hhmm: String,
    reply: Subject(DashboardState),
  )
}

fn start_state_holder(initial: DashboardState) -> Subject(HolderMsg) {
  let parent = process.new_subject()
  let _ =
    process.spawn(fn() {
      let inbox = process.new_subject()
      process.send(parent, inbox)
      holder_loop(inbox, initial)
    })
  let assert Ok(inbox) = process.receive(parent, 1000)
  inbox
}

fn holder_loop(inbox: Subject(HolderMsg), state: DashboardState) {
  let next = case process.receive_forever(inbox) {
    SetRelays(r, reply) -> {
      let updated = DashboardState(..state, relays: r)
      process.send(reply, updated)
      updated
    }
    Tick(r, reply) -> {
      let res = step_tick(state, r)
      process.send(reply, res)
      res.0
    }
    SetWeather(fc, hhmm, reply) -> {
      let updated = DashboardState(..state, forecast: fc, hhmm: hhmm)
      process.send(reply, updated)
      updated
    }
  }
  holder_loop(inbox, next)
}

fn update_holder_relays(
  inbox: Subject(HolderMsg),
  relays: Int,
) -> DashboardState {
  process.call(inbox, 1000, fn(reply) { SetRelays(relays, reply) })
}

fn tick_holder(
  inbox: Subject(HolderMsg),
  relays: Int,
) -> #(DashboardState, Bool) {
  process.call(inbox, 1000, fn(reply) { Tick(relays, reply) })
}

fn replace_holder_weather(
  inbox: Subject(HolderMsg),
  fc: Result(Forecast, String),
  hhmm: String,
) -> DashboardState {
  process.call(inbox, 1000, fn(reply) { SetWeather(fc, hhmm, reply) })
}

// --- PCF8574 & I2C Bus Helpers ---

fn set_pcf8574_relays(bus: Port, relays: Int) {
  let hw_byte = 0xFF - relays
  let msg = #(atom.create("write_bytes"), 0x24, <<hw_byte>>)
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
