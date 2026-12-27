import gleam/io
import maze

pub fn main() {
  io.println("Starting")
  walk()
  maze.turn_left()
  io.println("Finished")
}

fn walk() -> Nil {
  case maze.can_move() {
    True -> {
      maze.move()
      walk()
    }
    False -> Nil
  }
}
