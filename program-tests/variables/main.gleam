import gleam/int
import gleam/io
import maze

pub type Point {
  Point(x: Int, y: Int)
}

pub fn main() {
  let steps = walk(0)
  let point = Point(steps, 0)
  let label = case int.parse("7") {
    Ok(number) -> int.to_string(number + point.x)
    Error(_) -> "none"
  }
  io.println(label)
  maze.turn_left()
}

fn walk(count: Int) -> Int {
  case maze.can_move() {
    True -> {
      maze.move()
      walk(count + 1)
    }
    False -> count
  }
}
