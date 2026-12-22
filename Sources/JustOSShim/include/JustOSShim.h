// Android only: stands in for Darwin's `os` module so `import os` (VM/Poll.swift, for os_unfair_lock) compiles
// unchanged; the lock itself is Util/PortablePlatform.swift's pthread mutex. Just's Android build maps the name with
// `-module-alias os=JustOSShim` (Package.swift). Keeping the VM sources byte-identical keeps the bytecode engine
// identity equal to the Apple build's, so one .justbc file loads on iOS and Android.
#pragma once
