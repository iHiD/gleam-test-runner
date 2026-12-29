//// Passes a call to one of a world's functions to the engine, and returns the reply.

/// Sends one call with the line of the program that made it, and returns the reply's value.
/// It stops the program if the engine replies with an error, or says the scenario is complete.
@external(erlang, "interop_ffi", "exec")
pub fn exec(name: String, line: Int, args: List(String)) -> String

@external(erlang, "erlang", "integer_to_binary")
pub fn from_int(value: Int) -> String

@external(erlang, "erlang", "binary_to_integer")
pub fn to_int(value: String) -> Int

pub fn from_bool(value: Bool) -> String {
  case value {
    True -> "true"
    False -> "false"
  }
}

pub fn to_bool(value: String) -> Bool {
  value == "true"
}
