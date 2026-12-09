import gleam/int
import gleam/result

pub type Forecast {
  Forecast(
    weather_code: Int,
    temp_min_tenths: Int,
    temp_max_tenths: Int,
    sunshine_tenths: Int,
  )
}

pub const api_host = "api.open-meteo.com"

pub fn build_http_request(lat_str: String, lon_str: String) -> String {
  "GET /v1/forecast?latitude="
  <> lat_str
  <> "&longitude="
  <> lon_str
  <> "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunshine_duration"
  <> "&timezone=Europe%2FBrussels&forecast_days=1 HTTP/1.0\r\n"
  <> "Host: " <> api_host <> "\r\n"
  <> "Connection: close\r\n\r\n"
}

/// Pure BEAM bit-syntax JSON extractor (zero gleam/string OTP BIFs -> 100% AtomVM safe)

pub fn parse_response(raw_http: String) -> Result(Forecast, String) {
  let bits = <<raw_http:utf8>>

  // 1. Check HTTP 200 OK status line before scanning JSON
  use _ <- result.try(check_http_200(bits))

  // 2. Jump directly past "\"daily\":{"
  use daily_bits <- result.try(
    find_after(bits, <<"\"daily\":{":utf8>>)
    |> result.replace_error("missing daily block"),
  )

  // 3. Extract the 4 daily fields
  use code <- result.try(extract_int(daily_bits, <<"\"weather_code\":[":utf8>>))
  use max_t <- result.try(extract_tenths( daily_bits,
    <<"\"temperature_2m_max\":[":utf8>>, ))
  use min_t <- result.try(extract_tenths( daily_bits,
    <<"\"temperature_2m_min\":[":utf8>>, ))
  use sun_t <- result.try(extract_tenths( daily_bits,
    <<"\"sunshine_duration\":[":utf8>>, ))

  let sun_hours_tenths = { sun_t + 1800 } / 3600

  Ok(Forecast(
    weather_code: code,
    temp_min_tenths: min_t,
    temp_max_tenths: max_t,
    sunshine_tenths: sun_hours_tenths,
  ))
}

fn check_http_200(bits: BitArray) -> Result(Nil, String) {
  case bits {
    <<"HTTP/1.0 200":utf8, _:bits>> -> Ok(Nil)
    <<"HTTP/1.1 200":utf8, _:bits>> -> Ok(Nil)
    // Allow raw JSON strings in unit tests without an HTTP status line
    <<"{":utf8, _:bits>> -> Ok(Nil)
    _ -> Error("HTTP status not 200")
  }
}


fn find_after(haystack: BitArray, needle: BitArray) -> Result(BitArray, String) {
  let n_bytes = byte_len(needle)
  case haystack {
    <<prefix:bytes-size(n_bytes), rest:bits>> if prefix == needle -> Ok(rest)
    <<_:8, rest:bits>> -> find_after(rest, needle)
    _ -> Error("key not found")
  }
}

@external(erlang, "erlang", "byte_size")
fn byte_len(b: BitArray) -> Int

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

pub fn format_tenths(tenths: Int) -> String {
  let #(prefix, abs_t) = case tenths < 0 {
    True -> #("-", 0 - tenths)
    False -> #("", tenths)
  }
  prefix <> int.to_string(abs_t / 10) <> "." <> int.to_string(abs_t % 10)
}

pub fn format_hhmm(
  datetime: #(#(Int, Int, Int), #(Int, Int, Int)),
  offset_hours: Int,
) -> String {
  let #(_, #(utc_h, min, _)) = datetime
  let local_h = { utc_h + offset_hours + 24 } % 24
  pad2(local_h) <> ":" <> pad2(min)
}

fn pad2(n: Int) -> String {
  case n < 10 {
    True -> "0" <> int.to_string(n)
    False -> int.to_string(n)
  }
}

