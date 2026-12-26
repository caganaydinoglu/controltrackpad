# ControlTrackpad

**English** · [Türkçe](#türkçe)

Turn the built-in MacBook trackpad into a multi-zone control surface while you hold **Control (⌃)**. A menu-bar utility for macOS 13+, built with Swift, SwiftUI and AppKit. Created by **Çağan Aydınoğlu** ([@caganaydinoglu](https://github.com/caganaydinoglu)).

> **Private API & distribution warning**
> ControlTrackpad reads raw per-finger data through Apple's private `MultitouchSupport.framework` (`dlopen` at runtime) and uses private `DisplayServices` APIs for brightness on Apple Silicon. It is therefore **not eligible for the Mac App Store** and must be built and signed locally. These private interfaces are unsupported and may change in future macOS releases.

## Features

- **Right edge** — drag vertically to change output volume (CoreAudio), with a live meter HUD.
- **Left edge** — drag vertically to change display brightness (private DisplayServices with CoreGraphics fallback).
- **Top edge** — 5-slot shortcut bar: hover to preview a slot, dwell briefly to run its action (apps, shortcuts, shell commands, presets).
- **Bottom edge** — drag horizontally to seek media (hardware fast-forward / rewind keys).
- **Center** — draw `$1 Unistroke` gestures: built-in shapes (circle, check, V, L) plus your own recorded shapes bound to any action.
- **Cursor suppression** — while Control is held and a finger is on the trackpad, trackpad cursor movement and clicks are swallowed by an event tap; an external mouse keeps working.
- **Fail-safe** — every exit path (Control release, sleep, terminate, SIGINT/SIGTERM/SIGHUP) restores the pointer and resets state; the event tap and trackpad reader re-arm automatically after wake; the feature has a master on/off switch.
- **Zone guide overlay & HUD** — toggleable on-screen pads showing active zones, slot chips, live stroke trail and value meters.
- **Onboarding** — Accessibility and Input Monitoring status in Settings with deep links to System Settings.
- **No Dock icon** — runs as an accessory (`LSUIElement`) with a menu-bar status item.

## Requirements

- macOS 13 or newer (Apple Silicon or Intel; brightness control on Apple Silicon uses private DisplayServices).
- A built-in multi-touch trackpad.
- **Accessibility** permission (event tap & synthesized events).
- **Input Monitoring** permission (raw trackpad data via MultitouchSupport).
- Xcode Command Line Tools (Swift 5.9+). No third-party dependencies.

## Build & Run

```bash
Scripts/build-app.sh          # builds release and assembles build/ControlTrackpad.app
open build/ControlTrackpad.app
```

Or run straight from Swift Package Manager:

```bash
swift build -c release
```

Build artifacts are placed in `~/Library/Caches/ControlTrackpad-build` (override with `CONTROLTRACKPAD_SCRATCH`), keeping the repository clean.

### Permissions

1. On first launch, grant **Accessibility** in System Settings → Privacy & Security → Accessibility (the app opens the prompt / deep link).
2. Grant **Input Monitoring** in System Settings → Privacy & Security → Input Monitoring. Raw trackpad devices only appear after this grant; restart the app if needed (Settings → Permissions → *Restart ControlTrackpad*).

> **Ad-hoc signature caveat:** the build script signs the bundle ad-hoc (`codesign --sign -`). macOS treats every rebuilt binary as a new app, so permissions must be re-granted after each rebuild unless you sign with a stable Developer ID / local certificate.

## Usage

Hold **Control** (left, right, or either — configurable in Settings) and touch the trackpad:

| Area | Action |
| --- | --- |
| Left edge | Brightness (drag up = brighter) |
| Right edge | Volume (drag up = louder) |
| Top edge | Shortcut bar: hover a slot to preview, dwell to run |
| Bottom edge | Media seek (drag left/right) |
| Center | Draw a shape gesture |

Release Control or lift your fingers to end the session. All thresholds, feature toggles, top-bar slots and custom gesture shapes are editable in **Settings…** from the menu-bar item.

## Architecture

```
Sources/ControlTrackpad/
  main.swift                 manual NSApplication bootstrap
  App/                       AppDelegate, MainController, EventTapController, FailSafe
  Input/                     MultitouchReader (private framework), TrackpadProbe
  Gestures/                  ControlPadController (zone engine), GestureClassifier, Unistroke, ControlMode
  Actions/                   ActionRouter, PresetActions, AudioController, BrightnessController, ShortcutRunner
  Settings/                  AppSettings + SwiftUI settings tabs and window
  UI/                        HUD (NSPanel) and GuideOverlay (full-screen overlay)
  Permissions/               PermissionManager
Resources/Info.plist         LSUIElement bundle metadata
Resources/AppIcon.icns       app icon (generated from Resources/ControlTrackpadLogo.jpeg)
Scripts/build-app.sh         build + .app assembly + ad-hoc signing
Scripts/make-icon.sh         regenerates AppIcon.icns from the logo with a rounded mask
```

- Coordinates are normalized `0...1` with **y pointing up** everywhere (touch samples, zones, overlay, recorder).
- `ControlPadController` consumes normalized frames from `MTReader.onTouches` and dispatches through `ActionRouter`; it never executes actions directly.
- `CGEvent.tapCreate` suppresses mouse events only while Control is down (`shouldSuppressMouseEvents()` returns `ControlPadController.trackpadFingerActive`), so an external mouse is unaffected when the trackpad is idle.

## License

MIT — see [LICENSE](LICENSE).

---

# Türkçe

[English](#controltrackpad) · **Türkçe**

**Control (⌃)** tuşunu basılı tutarken MacBook'un dahili trackpad'ini çok bölgeli bir kontrol yüzeyine dönüştüren menü çubuğu uygulaması. macOS 13+ için Swift, SwiftUI ve AppKit ile yazılmıştır. Geliştirici: **Çağan Aydınoğlu** ([@caganaydinoglu](https://github.com/caganaydinoglu)).

> **Özel API ve dağıtım uyarısı**
> ControlTrackpad, parmak başına ham veriyi Apple'ın özel `MultitouchSupport.framework` çerçevesinden (`dlopen` ile çalışma zamanında) okur ve Apple Silicon'da parlaklık için özel `DisplayServices` API'lerini kullanır. Bu nedenle **Mac App Store'a uygun değildir**; yerelde derlenip imzalanmalıdır. Bu özel arayüzler resmî olarak desteklenmez ve gelecekteki macOS sürümlerinde değişebilir.

## Özellikler

- **Sağ kenar** — ses seviyesini değiştirmek için dikey sürükleyin (CoreAudio), canlı göstergeli HUD eşlik eder.
- **Sol kenar** — ekran parlaklığını değiştirmek için dikey sürükleyin (özel DisplayServices, yedek olarak CoreGraphics).
- **Üst kenar** — 5 yuvalı kısayol çubuğu: bir yuvanın üzerinde bekleyerek önizleyin, kısa bir süre bekleyince eylemi çalışsın (uygulamalar, kısayollar, kabuk komutları, hazır eylemler).
- **Alt kenar** — medya araması için yatay sürükleyin (donanım ileri / geri sarma tuşları).
- **Merkez** — `$1 Unistroke` hareketleri çizin: hazır şekiller (daire, onay işareti, V, L) ve herhangi bir eyleme bağlanabilen kendi kaydettiğiniz şekiller.
- **İmleç bastırma** — Control basılıyken ve trackpad'de parmak varken trackpad'den gelen imleç hareketleri ve tıklamalar bir event tap ile yutulur; harici fare çalışmaya devam eder.
- **Güvenlik ağı** — her çıkış yolu (Control'ün bırakılması, uyku, kapatma, SIGINT/SIGTERM/SIGHUP) imleci geri yükler ve durumu sıfırlar; event tap ve trackpad okuyucu uykudan uyanınca otomatik olarak yeniden devreye girer; özelliğin ana açma/kapama anahtarı vardır.
- **Bölge rehberi katmanı ve HUD** — açılıp kapatılabilen ekran üstü gösterimler; etkin bölgeleri, yuva çiplerini, canlı çizim izini ve değer göstergelerini gösterir.
- **Kurulum yardımı** — Ayarlar'da Erişilebilirlik ve Giriş İzleme durumu, Sistem Ayarları'na doğrudan bağlantılarla.
- **Dock simgesi yok** — menü çubuğu öğesiyle erişim uygulaması (`LSUIElement`) olarak çalışır.

## Gereksinimler

- macOS 13 veya üzeri (Apple Silicon ya da Intel; Apple Silicon'da parlaklık kontrolü özel DisplayServices kullanır).
- Dahili çok dokunmatik trackpad.
- **Erişilebilirlik** izni (event tap ve sentezlenen olaylar).
- **Giriş İzleme** izni (MultitouchSupport üzerinden ham trackpad verisi).
- Xcode Command Line Tools (Swift 5.9+). Üçüncü taraf bağımlılık yoktur.

## Derleme ve Çalıştırma

```bash
Scripts/build-app.sh          # release derler ve build/ControlTrackpad.app paketini oluşturur
open build/ControlTrackpad.app
```

Ya da doğrudan Swift Package Manager ile:

```bash
swift build -c release
```

Derleme çıktıları depoyu temiz tutmak için `~/Library/Caches/ControlTrackpad-build` altında tutulur (`CONTROLTRACKPAD_SCRATCH` ile değiştirilebilir).

### İzinler

1. İlk açılışta Sistem Ayarları → Gizlilik ve Güvenlik → Erişilebilirlik bölümünden **Erişilebilirlik** iznini verin (uygulama istemi / doğrudan bağlantıyı açar).
2. Sistem Ayarları → Gizlilik ve Güvenlik → Giriş İzleme bölümünden **Giriş İzleme** iznini verin. Ham trackpad cihazları ancak bu izinden sonra görünür; gerekirse uygulamayı yeniden başlatın (Ayarlar → İzinler → *Restart ControlTrackpad*).

> **Ad-hoc imza uyarısı:** derleme betiği paketi ad-hoc imzalar (`codesign --sign -`). macOS her yeniden derlenen ikiliyi yeni bir uygulama sayar; sabit bir Developer ID / yerel sertifika kullanmadıkça izinler her derlemeden sonra yeniden verilmelidir.

## Kullanım

**Control** tuşunu (sol, sağ ya da herhangi biri — Ayarlar'dan seçilebilir) basılı tutun ve trackpad'e dokunun:

| Bölge | Eylem |
| --- | --- |
| Sol kenar | Parlaklık (yukarı sürükle = daha parlak) |
| Sağ kenar | Ses (yukarı sürükle = daha yüksek) |
| Üst kenar | Kısayol çubuğu: üzerinde bekleyerek önizle, bekleme süresi dolunca çalıştır |
| Alt kenar | Medya araması (sola/sağa sürükle) |
| Merkez | Şekil hareketi çiz |

Oturumu bitirmek için Control'ü bırakın ya da parmaklarınızı kaldırın. Tüm eşikler, özellik anahtarları, üst çubuk yuvaları ve özel hareket şekilleri menü çubuğu öğesindeki **Settings…** (Ayarlar) penceresinden düzenlenebilir.

## Mimari

```
Sources/ControlTrackpad/
  main.swift                 elle NSApplication başlatma
  App/                       AppDelegate, MainController, EventTapController, FailSafe
  Input/                     MultitouchReader (özel çerçeve), TrackpadProbe
  Gestures/                  ControlPadController (bölge motoru), GestureClassifier, Unistroke, ControlMode
  Actions/                   ActionRouter, PresetActions, AudioController, BrightnessController, ShortcutRunner
  Settings/                  AppSettings + SwiftUI ayar sekmeleri ve penceresi
  UI/                        HUD (NSPanel) ve GuideOverlay (tam ekran katman)
  Permissions/               PermissionManager
Resources/Info.plist         LSUIElement paket bilgileri
Resources/AppIcon.icns       uygulama simgesi (Resources/ControlTrackpadLogo.jpeg'den üretilir)
Scripts/build-app.sh         derleme + .app paketleme + ad-hoc imzalama
Scripts/make-icon.sh         logodan yuvarlak maskeli AppIcon.icns üretir
```

- Koordinatlar her yerde normalize `0...1` ve **y yukarı** yönlüdür (dokunma örnekleri, bölgeler, katman, kayıt aracı).
- `ControlPadController`, `MTReader.onTouches`'tan gelen normalize kareleri işler ve eylemleri `ActionRouter` üzerinden yönlendirir; eylemleri doğrudan çalıştırmaz.
- `CGEvent.tapCreate`, fare olaylarını yalnızca Control basılıyken bastırır (`shouldSuppressMouseEvents()` → `ControlPadController.trackpadFingerActive`); böylece trackpad boştayken harici fare etkilenmez.

## Lisans

MIT — ayrıntılar için [LICENSE](LICENSE).
