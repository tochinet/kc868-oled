import gleeunit
import gleeunit/should
import kc868_oled
import wifi

pub fn main() -> Nil {
  gleeunit.main()
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  let name = "Joe"
  let greeting = "Hello, " <> name <> "!"

  assert greeting == "Hello, Joe!"
}

// Additions 20261208
import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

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


