import gleeunit
import gleeunit/should
import kc868_oled

pub fn main() -> Nil {
  gleeunit.main()
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  let name = "Joe"
  let greeting = "Hello, " <> name <> "!"

  assert greeting == "Hello, Joe!"
}

pub fn toggle_relay_test() {
  // Toggling relay 0 from 0 gives 1; toggling again gives 0
  kc868_oled.handle_toggle("GET /toggle/0 HTTP/1.1", 0)
  |> should.equal(1)

  kc868_oled.handle_toggle("GET /toggle/0 HTTP/1.1", 1)
  |> should.equal(0)
}

