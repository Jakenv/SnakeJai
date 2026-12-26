# Simple Snake game written in Jai

``` bash
jai first.jai             # Debug build, logs to the terminal
jai first.jai -optimized  # Optimized build, logs to logs.txt next to the binary
```

My first small project in this language

## Viper boss fight

Every 10 points, Viper clears the obstacles and aims down a row or column.
Leave the dashed amber lane before it turns red. Only your head takes beam damage.
Eat three gold diamonds to defeat Viper and recover 1 HP, up to 3 HP.
Diamonds count toward your score and buffs.

## Windows cross-compilation on macOS

```sh
./build-windows.sh
```

The Windows script uses Jai at `../../jai` (override with `JAI_ROOT`) and Zig
(tested with 0.17.1). On first run it downloads and verifies FreeType 2.15.0.
Jai generates a Windows x64 object, then Zig links the game and the script
packages it with its assets in `dist/Snake-Windows-x64.zip`.
