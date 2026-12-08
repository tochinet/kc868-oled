import gleam/float
import gleam/int
import gleam/result
import gleam/string

pub type Forecast {
  Forecast(
    weather_code: Int,
    temp_min: Float,
    temp_max: Float,
    sunshine_hours: Float,
  )
}

/// Simple HTTP GET request for 
pub fn build_http_request(lat: Float, lon: Float) -> String {
  "GET /v1/forecast?latitude="
  <> float.to_string(lat)
  <> "&longitude="
  <> float.to_string(lon)
  <> "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunshine_duration"
  <> "&timezone=Europe%2FBrussels&forecast_days=1 HTTP/1.0\r\n"
  <> "Host: api.open-meteo.com\r\n"
  <> "Connection: close\r\n\r\n"
}

/// Parses Open-Meteo HTTP response body without external JSON dependencies
pub fn parse_response(raw_http: String) -> Result(Forecast, String) {
  let body = case string.split_once(raw_http, "\r\n\r\n") {
    Ok(#(_, b)) -> b
    Error(_) -> raw_http
  }

  use daily_sec <- result.try(case string.split_once(body, "\"daily\":{") {
    Ok(#(_, rest)) -> Ok(rest)
    Error(_) -> Error("missing daily block")
  })

  use code <- result.try(extract_first_int(daily_sec, "\"weather_code\":["))
  use t_max <- result.try(extract_first_float(daily_sec, "\"temperature_2m_max\":["))
  use t_min <- result.try(extract_first_float(daily_sec, "\"temperature_2m_min\":["))
  use sun_sec <- result.try(extract_first_float(daily_sec, "\"sunshine_duration\":["))

  let hours_raw = sun_sec /. 3600.0
  let hours_1dp = int.to_float(float.round(hours_raw *. 10.0)) /. 10.0

  Ok(Forecast(
    weather_code: code,
    temp_min: t_min,
    temp_max: t_max,
    sunshine_hours: hours_1dp,
  ))
}

fn extract_first_token(src: String, key: String) -> Result(String, String) {
  use #(_, after) <- result.try(
    string.split_once(src, key)
    |> result.replace_error("missing key: " <> key),
  )
  let token =
    after
    |> string.split("]")
    |> first_or_empty
    |> string.split(",")
    |> first_or_empty
    |> string.trim
  case token {
    "" -> Error("empty value for: " <> key)
    t -> Ok(t)
  }
}

fn extract_first_int(src: String, key: String) -> Result(Int, String) {
  use tok <- result.try(extract_first_token(src, key))
  int.parse(tok) |> result.replace_error("invalid int: " <> tok)
}

fn extract_first_float(src: String, key: String) -> Result(Float, String) {
  use tok <- result.try(extract_first_token(src, key))
  case float.parse(tok) {
    Ok(f) -> Ok(f)
    Error(_) ->
      int.parse(tok)
      |> result.map(int.to_float)
      |> result.replace_error("invalid float: " <> tok)
  }
}

fn first_or_empty(items: List(String)) -> String {
  case items {
    [head, ..] -> head
    [] -> ""
  }
}

/// Formats UTC {{Y,M,D},{H,Min,S}} from erlang:universaltime() into local "HH:MM"
/// offset_hours: +1 for CET (winter), +2 for CEST (summer)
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
