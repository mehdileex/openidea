// Self-test for the JavaScriptCore bundled in the AppImage.
// Run with: LD_LIBRARY_PATH=<appdir>/usr/lib <appdir>/usr/libexec/webkit2gtk-4.1/jsc jsc-self-test.js
// Prints JSC_SELFTEST_OK only when every check passed.

function check(condition, name) {
  if (!condition) {
    print("JSC_SELFTEST_FAIL " + name);
    quit(1);
  }
}

check(typeof Intl === "object", "intl");
check(new Intl.NumberFormat("en-US").format(1234567.5) === "1,234,567.5", "intl-format");
check(
  new Intl.NumberFormat("en-US", { notation: "compact", maximumFractionDigits: 1 }).format(1234) === "1.2K",
  "plugins-download-count",
);
check(new Intl.ListFormat("en-US").format(["A", "B"]) === "A and B", "intl-list");
check(
  new Intl.DateTimeFormat("en-US", { timeZone: "UTC" })
    .formatRangeToParts(new Date(0), new Date(86400000))
    .some((part) => part.source === "endRange"),
  "intl-date-range",
);
check(/\p{Letter}/u.test("\u00e9"), "unicode-property-escape");
check((12345678901234567890n * 2n).toString() === "24691357802469135780", "bigint");
check(new Function("a", "b", "return a + b")(20, 22) === 42, "function-constructor");
check(JSON.stringify({ a: [1, 2, 3] }) === '{"a":[1,2,3]}', "json");
check(new Map([[1, "a"]]).get(1) === "a", "map");
check(new Uint8Array([1, 2, 3]).reduce((a, b) => a + b, 0) === 6, "typed-array");
check(new Date(0).toISOString() === "1970-01-01T00:00:00.000Z", "date");

// A hot loop with the shape JIT tiers optimize; correctness is the assertion.
function hot(value) {
  return ((value * 2654435761) ^ (value >>> 7)) >>> 0;
}
var accumulator = 0;
for (var index = 0; index < 2000000; index++) {
  accumulator = (accumulator + hot(index)) >>> 0;
}
check(accumulator === 4173555136, "jit-loop");

// A real (tiny) WebAssembly module: type, function, export "f", body returns 42.
var moduleBytes = new Uint8Array([
  0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 127, 3, 2, 1, 0, 7, 5, 1, 1, 102, 0, 0, 10, 6, 1, 4, 0, 65, 42, 11,
]);
check(WebAssembly.validate(moduleBytes), "wasm-validate");
var wasm = new WebAssembly.Instance(new WebAssembly.Module(moduleBytes), {});
check(wasm.exports.f() === 42, "wasm-execute");

print("JSC_SELFTEST_OK");
