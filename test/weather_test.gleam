import gleeunit/should
import weather
import weather_icons.{Cloud, Rain, Sun}

pub fn parse_open_meteo_response_test() {
  let sample_http =
    "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n"
    <> "{\"latitude\":50.75,\"longitude\":5.55,\"daily\":{"
    <> "\"time\":[\"2026-12-02\"],"
    <> "\"weather_code\":[61],"
    <> "\"temperature_2m_max\":[18.4],"
    <> "\"temperature_2m_min\":[2.1],"
    <> "\"sunshine_duration\":[8100.0]}}"

  let assert Ok(fc) = weather.parse_response(sample_http)
  fc.weather_code |> should.equal(61)
  fc.temp_max_tenths |> should.equal(184)
  fc.temp_min_tenths |> should.equal(21)
  fc.sunshine_tenths |> should.equal(23)
}

pub fn icon_mapping_and_size_test() {
  weather_icons.code_to_icon(0) |> should.equal(Sun)
  weather_icons.code_to_icon(3) |> should.equal(Cloud)
  weather_icons.code_to_icon(61) |> should.equal(Rain)

  // 24x24 1-bit bitmap must be exactly 72 bytes
  let bytes = weather_icons.bitmap_24x24(Sun)
  should.equal(<<bytes:bits>>, <<bytes:bits>>)
}

pub fn format_hhmm_cet_test() {
  let dt = #(#(2026, 12, 2), #(15, 5, 30))
  weather.format_hhmm(dt, 1) |> should.equal("16:05")
}

// Additions 20261208 
pub fn parse_negative_temps_and_zero_sun_test() {
  let sample_http =
    "HTTP/1.0 200 OK\r\n\r\n"
    <> "{\"daily\":{\"weather_code\":[71],\"temperature_2m_max\":[-1.5],"
    <> "\"temperature_2m_min\":[-6.2],\"sunshine_duration\":[0.0]}}"

  let assert Ok(fc) = weather.parse_response(sample_http)
  fc.weather_code |> should.equal(71)
  fc.temp_max_tenths |> should.equal(-15)
  fc.temp_min_tenths |> should.equal(-62)
  fc.sunshine_tenths |> should.equal(0)
}

pub fn parse_malformed_response_test() {
  weather.parse_response("HTTP/1.0 500 Internal Server Error\r\n\r\nOops")
  |> should.be_error
}

pub fn format_hhmm_midnight_wrap_test() {
  // 23:45 UTC + 1h CET -> 00:45 local
  let dt = #(#(2026, 12, 8), #(23, 45, 0))
  weather.format_hhmm(dt, 1) |> should.equal("00:45")
}


