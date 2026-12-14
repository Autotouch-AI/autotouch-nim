# Package

version       = "0.1.0"
author        = "Autotouch AI"
description   = "Official Nim SDK for the Autotouch AI REST API — zero-dependency Nim 2.0+ client for leads, companies, and auth."
license       = "MIT"
srcDir        = "src"

# Dependencies

requires "nim >= 2.0.0"

task test, "Run the Autotouch SDK test suite":
  exec "nim c -r --path:src tests/test_autotouch.nim"
