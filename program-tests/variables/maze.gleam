import interop

pub fn move() -> Nil {
  move_at(0)()
}

pub fn move_at(line: Int) -> fn() -> Nil {
  fn() {
    let _ = interop.exec("move", line, [])
    Nil
  }
}

pub fn turn_left() -> Nil {
  turn_left_at(0)()
}

pub fn turn_left_at(line: Int) -> fn() -> Nil {
  fn() {
    let _ = interop.exec("turn_left", line, [])
    Nil
  }
}

pub fn can_move() -> Bool {
  can_move_at(0)()
}

pub fn can_move_at(line: Int) -> fn() -> Bool {
  fn() { interop.to_bool(interop.exec("can_move", line, [])) }
}
