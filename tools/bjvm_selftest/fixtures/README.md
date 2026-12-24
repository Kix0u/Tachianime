# bjvm self-test fixtures

Real compiled class files used to check that the vendored bjvm interpreter
executes Java and Kotlin bytecode through the Tachianime bridge.

| File | Source | Origin |
| --- | --- | --- |
| `Main.java`, `Main.class`, `Eggnog.class` | `Main.java` | bjvm upstream `test/test_files/array_clinit` (MIT) |
| `Hello.kt`, `HelloKt.class` | `Hello.kt` | bjvm upstream `test/test_files/kotlin_says_hi` (MIT) |

`Main` prints `Hey :)`; `HelloKt` prints the first 10 Fibonacci terms and
`Hello from Kotlin!` (needs `kotlin-stdlib` from `Resources/JvmRuntime`).
