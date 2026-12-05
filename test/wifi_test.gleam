//import gleeunit
import gleeunit/should
import wifi

pub fn toggle_relay_test() {
  // Toggling relay 0 from 0 gives 1; toggling again gives 0
  wifi.handle_toggle("GET /toggle/0 HTTP/1.1", 0)
  |> should.equal(1)

  wifi.handle_toggle("GET /toggle/0 HTTP/1.1", 1)
  |> should.equal(0)
}

