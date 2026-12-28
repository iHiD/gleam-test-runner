import gleam/io
import gleam/list
import maze

pub fn main() {
  io.println("Starting")
  maze.move()
  let total = count(3)
  io.println("never")
  total
}

fn count(n: Int) -> Int {
  let half = check(n)
  half + 1
}

fn check(n: Int) -> Int {
  list.map([n], fn(x) {
    let assert 0 = x % 2
    x
  })
  |> list.length
}
