//// Open-Meteo weather forecast client and AtomVM-safe bit-syntax JSON parser.
////
//// Design notes (AtomVM 0.8.0-dev):
//// - Depends on `wifi` (one-way) via `fetch/0`, keeping `wifi.gleam` purely transport-focused.
//// - Avoids `float.parse/1` (`erlang:binary_to_float/1` is unimplemented in AtomVM 0.8.0-dev)
////   and avoids `gleam/string` OTP `binary:split` BIFs by scanning `BitArray` bytes directly
////   using BEAM native bit-syntax matching (`<<d:8, rest:bits>>`).
//// - Temperatures and sunshine hours are stored as integer tenths (e.g., `-12` = `-1.2°C`,
////   `23` = `2.3h`) for exact, crash-free formatting on embedded targets.
//// - Extracts local `Europe/Brussels` `"current":{"time":"YYYY-MM-DDTHH:MM"}` from Open-Meteo
////   so the OLED clock starts accurate immediately without needing SNTP.

import gleam/int
import gleam/result
import secrets
import wifi

pub const api_host = "api.open-meteo.com"

pub type Forecast {
  Forecast(
    weather_code: Int,
    temp_min_tenths: Int,
    temp_max_tenths: Int,
    sunshine_tenths: Int,
    current_hhmm: String,
  )
}

/// Fetches today's forecast and current local time for the coordinates in `secrets.gleam`.
pub fn fetch() -> Result(Forecast, String) {
  let request = build_http_request(secrets.latitude, secrets.longitude)
  use response <- result.try(wifi.http_get(api_host, request))
  parse_response(response)
}

/// Builds a compact HTTP/1.0 GET request for Open-Meteo's `/v1/forecast` endpoint.
pub fn build_http_request(lat_str: String, lon_str: String) -> String {
  "GET /v1/forecast?latitude=" <> lat_str
  <> "&longitude=" <> lon_str
  <> "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunshine_duration"
  <> "&current=temperature_2m&timezone=Europe%2FBrussels&forecast_days=1 HTTP/1.0\r\n"
  <> "Host: " <> api_host
  <> "\r\n"
  <> "Connection: close\r\n\r\n"
}

/// Parses an Open-Meteo HTTP/1.0 response (or raw JSON string in unit tests).
pub fn parse_response(raw_http: String) -> Result(Forecast, String) {
  let bits = <<raw_http:utf8>>

  // 1. Verify HTTP 200 status line (or `{` for direct JSON unit tests)
  use _ <- result.try(check_http_200(bits))

  // 2. Extract current local "HH:MM" from `"current":{"time":"YYYY-MM-DDTHH:MM"`
  let hhmm = case find_after(bits, <<"\"current\":{":utf8>>) {
    Ok(cur_bits) ->
      case find_after(cur_bits, <<"\"time\":\"":utf8>>) {
        Ok(iso_bits) -> extract_iso_hhmm(iso_bits)
        Error(_) -> "--:--"
      }
    Error(_) -> "--:--"
  }

  // 3. Extract daily weather code, min/max temp (tenths of °C), and sunshine duration (tenths of h)
  use daily_bits <- result.try(
    find_after(bits, <<"\"daily\":{":utf8>>)
    |> result.replace_error("missing daily block"),
  )

  use code <- result.try(extract_int(daily_bits, <<"\"weather_code\":[":utf8>>))
  use max_t <- result.try(
    extract_tenths(daily_bits, <<"\"temperature_2m_max\":[":utf8>>),
  )
  use min_t <- result.try(
    extract_tenths(daily_bits, <<"\"temperature_2m_min\":[":utf8>>),
  )
  use sun_t <- result.try(
    extract_tenths(daily_bits, <<"\"sunshine_duration\":[":utf8>>),
  )

  // `sun_t` is in tenths of seconds; divide by 3600 (with +1800 rounding) -> tenths of hours
  let sun_hours_tenths = { sun_t + 1800 } / 3600

  Ok(Forecast(
    weather_code: code,
    temp_min_tenths: min_t,
    temp_max_tenths: max_t,
    sunshine_tenths: sun_hours_tenths,
    current_hhmm: hhmm,
  ))
}

/// Formats integer tenths as a decimal string (e.g., `-12` -> `"-1.2"`, `15` -> `"1.5"`).
pub fn format_tenths(tenths: Int) -> String {
  let #(prefix, abs_t) = case tenths < 0 {
    True -> #("-", 0 - tenths)
    False -> #("", tenths)
  }
  prefix <> int.to_string(abs_t / 10) <> "." <> int.to_string(abs_t % 10)
}

/// Advances an `"HH:MM"` clock string by 1 minute (used by the 60-second timer tick).
pub fn tick_minute(hhmm: String) -> String {
  case <<hhmm:utf8>> {
    <<h1:8, h2:8, ":":utf8, m1:8, m2:8>>
      if h1 >= 48
      && h1 <= 57
      && h2 >= 48
      && h2 <= 57
      && m1 >= 48
      && m1 <= 57
      && m2 >= 48
      && m2 <= 57
    -> {
      let h = { h1 - 48 } * 10 + { h2 - 48 }
      let m = { m1 - 48 } * 10 + { m2 - 48 }
      let total_min = { h * 60 + m + 1 } % 1440
      pad2(total_min / 60) <> ":" <> pad2(total_min % 60)
    }
    _ -> hhmm
  }
}

// --- Private Bit-Syntax Helpers ---
fn check_http_200(bits: BitArray) -> Result(Nil, String) {
  case bits {
    <<"HTTP/1.0 200":utf8, _:bits>> -> Ok(Nil)
    <<"HTTP/1.1 200":utf8, _:bits>> -> Ok(Nil)
    <<"{":utf8, _:bits>> -> Ok(Nil)
    _ -> Error("HTTP status not 200")
  }
}

/// Scans `haystack` byte-by-byte until `needle` matches, returning the remaining tail.
fn find_after(
  haystack: BitArray,
  needle: BitArray,
) -> Result(BitArray, String) {
  let n_bytes = byte_len(needle)
  case haystack {
    <<prefix:bytes-size(n_bytes), rest:bits>> if prefix == needle -> Ok(rest)
    <<_:8, rest:bits>> -> find_after(rest, needle)
    _ -> Error("key not found")
  }
}

@external(erlang, "erlang", "byte_size")
fn byte_len(b: BitArray) -> Int

/// Extracts `"HH:MM"` from `"YYYY-MM-DDTHH:MM..."` (10 date bytes + 'T' + 5 time bytes).
fn extract_iso_hhmm(iso_bits: BitArray) -> String {
  case iso_bits {
    <<_:bytes-size(10), "T":utf8, hhmm:bytes-size(5), _:bits>> ->
      bits_to_str(hhmm)
    _ -> "--:--"
  }
}

@external(erlang, "gleam_stdlib", "identity")
fn bits_to_str(b: BitArray) -> String

fn extract_int(src: BitArray, key: BitArray) -> Result(Int, String) {
  use after <- result.try(find_after(src, key))
  parse_signed_int(after, 1, 0, False)
}

fn extract_tenths(src: BitArray, key: BitArray) -> Result(Int, String) {
  use after <- result.try(find_after(src, key))
  parse_signed_tenths(after)
}

fn parse_signed_tenths(bits: BitArray) -> Result(Int, String) {
  case bits {
    <<" ":utf8, rest:bits>> -> parse_signed_tenths(rest)
    <<"-":utf8, rest:bits>> -> parse_unsigned_tenths(rest, -1, 0, False)
    _ -> parse_unsigned_tenths(bits, 1, 0, False)
  }
}

fn parse_unsigned_tenths(
  bits: BitArray,
  sign: Int,
  whole: Int,
  has_digit: Bool,
) -> Result(Int, String) {
  case bits {
    <<d:8, rest:bits>> if d >= 48 && d <= 57 ->
      parse_unsigned_tenths(rest, sign, whole * 10 + { d - 48 }, True)
    <<".":utf8, d:8, _:bits>> if has_digit && d >= 48 && d <= 57 ->
      Ok(sign * { whole * 10 + { d - 48 } })
    <<".":utf8, _:bits>> if has_digit -> Ok(sign * whole * 10)
    _ if has_digit -> Ok(sign * whole * 10)
    _ -> Error("bad number")
  }
}

fn parse_signed_int(
  bits: BitArray,
  sign: Int,
  acc: Int,
  has_digit: Bool,
) -> Result(Int, String) {
  case bits {
    <<" ":utf8, rest:bits>> if !has_digit ->
      parse_signed_int(rest, sign, acc, False)
    <<"-":utf8, rest:bits>> if !has_digit ->
      parse_signed_int(rest, -1, acc, False)
    <<d:8, rest:bits>> if d >= 48 && d <= 57 ->
      parse_signed_int(rest, sign, acc * 10 + { d - 48 }, True)
    _ if has_digit -> Ok(sign * acc)
    _ -> Error("bad int")
  }
}

fn pad2(n: Int) -> String {
  case n < 10 {
    True -> "0" <> int.to_string(n)
    False -> int.to_string(n)
  }
}
