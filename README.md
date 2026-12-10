# KC868-A6 Embedded Controller in Pure Gleam (AtomVM + AtomGL)

A pure-Gleam embedded controller running on a **KinCony KC868-A6** (ESP32-D0WD-V3) powered by **AtomVM 0.8.0-dev** and **AtomGL**.

It drives 6 relays over I2C via a mobile-friendly Port 80 web UI, renders live local weather forecasts and sunshine duration from Open-Meteo on a 128×64 monochrome SSD1306 OLED using vector primitives, and maintains a local clock—with zero `.erl` files in `src/` and full host-side unit testing via `gleeunit`.

---

## Design Philosophy

1. **Pure Gleam with Strict FFI Boundaries:**
   There are no hand-written `.erl` files in `src/`. All Erlang/AtomVM `@external` bindings are kept private (`fn`, never `pub fn`) inside the specific driver module that owns the hardware or socket (`wifi.gleam`, `oled.gleam`, `kc868_oled.gleam`). Higher-level modules and unit tests never touch `Dynamic` values.
2. **One-Way Module Dependencies:**
   - `wifi.gleam` — Generic Wi-Fi STA setup, plain-TCP HTTP GET client, and Port 80 HTTP server (zero weather or OLED knowledge).
   - `weather.gleam` — Imports `wifi`; fetches Open-Meteo forecasts, parses JSON via native BEAM bit-syntax, and tracks local `HH:MM` time.
   - `weather_icons.gleam` — Pure vector icon definitions (`circle`, `rounded_rect`, `polygon`, `rect`) that scale from 128×64 monochrome OLED to future 320×240 color TFT displays (AZ-Touch ILI9341).
   - `oled.gleam` — AtomGL display driver rendering a bounded `ScreenModel` with automatic width clipping so text never wraps across screen edges.
   - `kc868_oled.gleam` — Thin hardware coordinator owning the PCF8574 relay expander and pure `DashboardState` transitions.
3. **Host-First Testability (`gleeunit`):**
   Every non-trivial state transition, HTTP route parser, Erlang tuple unwrapper, bit-syntax JSON decoder, and display layout projection is written as a pure function tested natively on Linux Mint with `gleam test`.
4. **Embedded Resilience & AtomVM `0.8.0-dev` Compatibility:**
   - **Zero runtime float or OTP string-BIF dependencies:** AtomVM `0.8.0-dev` omits `erlang:binary_to_float/1` and several `binary`/`string` BIFs (`string:slice/3`, `binary:split/2`). All decimals (temperatures, sunshine hours) are parsed via BEAM bit-syntax (`<<d:8, rest:bits>>`) into integer tenths (`-12` → `"-1.2"`).
   - **Event-driven TCP client:** Outgoing HTTP requests use `{active, true}` with a `Selector` timeout rather than passive `gen_tcp:recv`, preventing race conditions when servers close immediately after short responses.
   - **Bounded client timeouts:** Incoming HTTP connections enforce a 2-second `recv` timeout so stalled or half-open browser sockets never block the main loop.

---

## Hardware & Pinout (KinCony KC868-A6)

| Peripheral | Interface | Pins / Address | Notes |
| :--- | :--- | :--- | :--- |
| **MCU** | ESP32-D0WD-V3 | 4 MB Flash | Custom AtomVM `0.8.0-dev` @ `0x10000` |
| **I2C Bus** | Hardware I2C0 | `SDA = GPIO 4`, `SCL = GPIO 15` | `100 kHz` (`port:call` I2C driver) |
| **Relays (×6)** | PCF8574 | I2C `0x24` | Active-low (`0xFF - relay_mask`) |
| **OLED Display** | SSD1306 (128×64) | I2C `0x3C` | AtomGL `"solomon-systech,ssd1306"` |
| **Future RF** | CC1101 (868 MHz) | VSPI (`18/19/23/5`, `GPIO 22`) | 2×4 nRF24L01 header (panStamp SWAP) |
| **Future TFT** | AZ-Touch (ILI9341) | SPI | AtomGL `"ilitek,ili9341"` |

---

## Project Structure

```text
kc868_oled/
├── src/
│   ├── kc868_oled.gleam     # Entrypoint, PCF8574 relay I2C, pure DashboardState machine
│   ├── oled.gleam           # AtomGL SSD1306 port wrapper & pixel-bounded ScreenModel renderer
│   ├── weather.gleam        # Open-Meteo client, bit-syntax JSON/time parser, minute clock
│   ├── weather_icons.gleam  # 24×24 vector weather icons (circle, rounded_rect, polygon, rect)
│   ├── wifi.gleam           # Wi-Fi STA, {active, true} HTTP GET client, Port 80 web server
│   ├── secrets_.gleam       # Template for Wi-Fi credentials & coordinates (copy to secrets.gleam)
│   └── secrets.gleam        # Local credentials & lat/lon (gitignored)
├── test/
│   ├── kc868_oled_test.gleam
│   └── weather_test.gleam
└── update                   # Builds Gleam, packs .avm via packbeam, flashes to 0x1d0000

