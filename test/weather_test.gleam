import gleam/list
import gleeunit/should
import weather
import weather_icons.{Cloud, PartlyCloudy, Rain, Snow, Storm, Sun}

pub fn parse_real_glons_response_test() {
  let sample_http =
    "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n"
    <> "{\"latitude\":50.746,\"longitude\":5.539,\"utc_offset_seconds\":3600,"
    <> "\"timezone\":\"Europe/Brussels\",\"current\":{\"time\":\"2026-12-09T21:16\",\"temperature_2m\":0.4},"
    <> "\"daily\":{\"time\":[\"2026-12-09\"],\"weather_code\":[51],"
    <> "\"temperature_2m_max\":[1.5],\"temperature_2m_min\":[-1.2],\"sunshine_duration\":[8100.00]}}"

  let assert Ok(fc) = weather.parse_response(sample_http)
  fc.weather_code |> should.equal(51)
  fc.temp_max_tenths |> should.equal(15)
  fc.temp_min_tenths |> should.equal(-12)
  fc.sunshine_tenths |> should.equal(23)
  fc.current_hhmm |> should.equal("21:16")
}

pub fn parse_http_error_status_test() {
  weather.parse_response("HTTP/1.0 400 Bad Request\r\n\r\n{\"error\":true}")
  |> should.equal(Error("HTTP status not 200"))
}

pub fn format_tenths_test() {
  weather.format_tenths(0) |> should.equal("0.0")
  weather.format_tenths(15) |> should.equal("1.5")
  weather.format_tenths(-12) |> should.equal("-1.2")
  weather.format_tenths(-5) |> should.equal("-0.5")
}

pub fn tick_minute_test() {
  weather.tick_minute("21:16") |> should.equal("21:17")
  weather.tick_minute("21:59") |> should.equal("22:00")
  weather.tick_minute("23:59") |> should.equal("00:00")
  weather.tick_minute("--:--") |> should.equal("--:--")
}

pub fn icon_mapping_and_primitives_test() {
  weather_icons.code_to_icon(0) |> should.equal(Sun)
  weather_icons.code_to_icon(2) |> should.equal(PartlyCloudy)
  weather_icons.code_to_icon(3) |> should.equal(Cloud)
  weather_icons.code_to_icon(51) |> should.equal(Rain)
  weather_icons.code_to_icon(71) |> should.equal(Snow)
  weather_icons.code_to_icon(95) |> should.equal(Storm)

  // Every icon kind must produce at least 3 AtomGL primitive tuples
  [Sun, PartlyCloudy, Cloud, Rain, Snow, Storm]
  |> list.each(fn(kind) {
    let prims = weather_icons.atomgl_icon(0, 24, kind)
    { list.length(prims) >= 3 } |> should.equal(True)
  })
}
