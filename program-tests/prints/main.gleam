import gleam/io
import gleam/list
import maze

pub fn main() {
  io.print("one\ttwo ")
  maze.move()
  list.each(["a", "b"], io.println)
  say("last")
}

fn say(text: String) -> Nil {
  io.println(text)
}
