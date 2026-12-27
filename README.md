# ControlTrackpad

<img src="docs/app-icon.png" width="112" align="right" alt="ControlTrackpad app icon" />

**English** · [Türkçe](#türkçe) · [Download](https://github.com/caganaydinoglu/controltrackpad/releases/latest)

**Free and open-source software (MIT).** Turn the built-in MacBook trackpad into a multi-zone control surface while you hold **Control (⌃)**. A lightweight, battery-friendly menu-bar utility for macOS 13+, built with Swift, SwiftUI and AppKit. Created by **Çağan Aydınoğlu** ([@caganaydinoglu](https://github.com/caganaydinoglu)).

[![Latest release](https://img.shields.io/github/v/release/caganaydinoglu/controltrackpad)](https://github.com/caganaydinoglu/controltrackpad/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **Private API & distribution warning**
> ControlTrackpad reads raw per-finger data through Apple's private `MultitouchSupport.framework` (`dlopen` at runtime) and uses private `DisplayServices` APIs for brightness on Apple Silicon. It is therefore **not eligible for the Mac App Store** and must be built and signed locally (or downloaded from this repository's releases). These private interfaces are unsupported and may change in future macOS releases.

## Install in one step

Copy this into Terminal — it downloads the latest release, verifies its SHA-256 checksum, installs `ControlTrackpad.app` into `/Applications` and opens it:

```bash
curl -fsSL https://github.com/caganaydinoglu/controltrackpad/releases/latest/download/install.sh | bash
```

Prefer doing it by hand? On the [latest release](https://github.com/caganaydinoglu/controltrackpad/releases/latest) page:

- **DMG** — open `ControlTrackpad.dmg`, drag **ControlTrackpad** onto *Applications*, then launch it from Launchpad.
- **ZIP** — unzip `ControlTrackpad-<version>.zip` and move the app to *Applications*.
- Because the app is ad-hoc signed (not notarized), macOS may ask you to confirm on first launch: right-click the app → **Open**, or click **Open Anyway** in System Settings → Privacy & Security. The `install.sh` script above clears the download quarantine for you.

After launching, grant the two permissions below and restart the app if Input Monitoring was still pending.

## Screenshots

**Native Liquid Glass HUD** — volume and brightness show a 16-segment level bar in a glass capsule; it adapts to light and dark mode.

| Light | Dark |
| --- | --- |
| ![HUD light](docs/hud-light.png) | ![HUD dark](docs/hud-dark.png) |

**Zone guide overlay** — the on-screen map of the trackpad zones, top-bar slots and live gesture trail.

| Light | Dark |
| --- | --- |
| ![Guide light](docs/guide-light.png) | ![Guide dark](docs/guide-dark.png) |

**Settings** — thresholds with a live zone preview, top-bar slots, gesture shapes, permissions and about.

| Zones | General |
| --- | --- |
| ![Zones tab](docs/settings.png) | ![General tab](docs/general-en.png) |

**Top bar slots**

![Top bar tab](docs/topbar.png)

## Features

- **Right edge** — drag vertically to change output volume (CoreAudio), with a native glass HUD.
- **Left edge** — drag vertically to change display brightness (private DisplayServices with CoreGraphics fallback).
- **Top edge** — 5-slot shortcut bar: hover to preview a slot, dwell briefly to run its action (apps, shortcuts, shell commands, presets).
- **Bottom edge** — drag horizontally to seek media (hardware fast-forward / rewind keys).
- **Center** — draw `$1 Unistroke` gestures: built-in shapes (circle, check, V, L) plus your own recorded shapes bound to any action.
- **Haptic feedback** — one soft detent per 1/16 level step while dragging volume or brightness (5 steps feel like 5 distinct ticks), a subtle snap when moving between top-bar slots or when a shape is recognized, a light tap when an action fires. Toggleable in Settings.
- **English & Turkish UI** — the interface follows the system language by default; Settings → General → Language switches between System, English and Türkçe.
- **Cursor suppression** — while Control is held and a finger is on the trackpad, trackpad cursor movement and clicks are swallowed by an event tap; an external mouse keeps working.
- **Native HUD** — Liquid Glass card (`NSGlassEffectView` on macOS 26+) with SF Symbols and a system-style level bar, positioned top-right like the system volume/brightness HUD.
- **Fail-safe** — every exit path (Control release, sleep, terminate, SIGINT/SIGTERM/SIGHUP) restores the pointer and resets state; the event tap and trackpad reader re-arm automatically after wake; the feature has a master on/off switch.
- **Zone guide overlay** — toggleable on-screen diagram showing active zones, slot chips, live stroke trail and value meters.
- **Onboarding** — Accessibility and Input Monitoring status in Settings with deep links to System Settings.
- **No Dock icon** — runs as an accessory (`LSUIElement`) with a menu-bar status item.

## Battery & resource usage

ControlTrackpad is designed to cost effectively nothing while idle:

- **Trackpad reader is on-demand.** The MultitouchSupport device stream starts on Control down and stops on Control up, so no touch callbacks run at rest.
- **Event tap is split.** A tiny tap listens only for modifier-key changes while idle; the mouse-event tap (which sees cursor movement) is created only while Control is held and torn down immediately on release.
- **No polling timers.** Settings changes arrive through Combine instead of a 3-second timer; sleep/wake uses `NSWorkspace` notifications. The only timers are one-shot retries when Accessibility is missing and probing that stops once the trackpad is found.
- **No background agents, launch daemons, network calls or telemetry.** The app is quiet when you are not holding Control.
- **Lazy UI.** The HUD panel is created once and reused; the guide overlay renders only during a gesture or while the guide is open.

## Security & privacy

- **Free & open source (MIT).** Every line is in this repository; build it yourself if you prefer (`Scripts/build-app.sh`).
- **No network access, no analytics, no telemetry, no crash reporting.** Nothing leaves your Mac.
- **No privileged helper, no root, no background daemon.** Everything runs as your user inside one menu-bar app.
- **Minimal permissions.** Only Accessibility (event tap and synthesized shortcuts) and Input Monitoring (raw trackpad data). Settings are stored locally in `UserDefaults`; no personal data is collected or uploaded.
- **Event suppression is narrowly scoped.** Mouse events are swallowed only while Control is held *and* fingers are on the built-in trackpad; an external mouse is unaffected when the trackpad is idle. `FailSafe` always tears down taps and resets state on sleep, quit and signals.
- **Hardened runtime.** The `.app` is signed with the hardened runtime (`codesign --options runtime`); ad-hoc signatures are used because there is no paid distribution certificate.
- **User-configured actions only.** Shell commands, shortcuts and app launches run exactly what you configure in Settings — the app never executes remote input. The relaunch helper passes the app path as a positional argument (no shell interpolation).
- **Verified downloads.** The installer checks the release archive's SHA-256 against `checksums.txt` from the same release before installing; the script itself is readable at [`Scripts/install.sh`](Scripts/install.sh).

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

Universal (arm64 + x86_64) build and release packaging:

```bash
CONTROLTRACKPAD_UNIVERSAL=1 Scripts/build-app.sh release
Scripts/package-release.sh 0.1.0     # dist/*.zip, *.dmg, checksums.txt
```

Or run straight from Swift Package Manager:

```bash
swift build -c release
```

Build artifacts are placed in `~/Library/Caches/ControlTrackpad-build` (override with `CONTROLTRACKPAD_SCRATCH`), keeping the repository clean.

### Permissions

1. On first launch, grant **Accessibility** in System Settings → Privacy & Security → Accessibility (the app opens the prompt / deep link).
2. Grant **Input Monitoring** in System Settings → Privacy & Security → Input Monitoring. Raw trackpad devices only appear after this grant; restart the app if needed (Settings → Permissions → *Restart ControlTrackpad*).

> **Ad-hoc signature caveat:** the build script signs the bundle ad-hoc. macOS treats every rebuilt binary as a new app, so permissions must be re-granted after each rebuild unless you sign with a stable Developer ID / local certificate.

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
  App/                       AppDelegate, MainController, EventTapController, FailSafe, Haptics, Localization, Haptics, Localization
  Input/                     MultitouchReader (private framework), TrackpadProbe
  Gestures/                  ControlPadController (zone engine), GestureClassifier, Unistroke, ControlMode
  Actions/                   ActionRouter, PresetActions, AudioController, BrightnessController, ShortcutRunner
  Settings/                  AppSettings + SwiftUI settings tabs and window
  UI/                        HUD (glass NSPanel) and GuideOverlay (full-screen overlay)
  Permissions/               PermissionManager
Resources/Info.plist         LSUIElement bundle metadata
Resources/AppIcon.icns       app icon (generated from Resources/ControlTrackpadLogo.jpeg)
docs/                        README screenshots (HUD, guide overlay, settings, icon)
Scripts/build-app.sh         build + .app assembly + hardened-runtime ad-hoc signing
Scripts/package-release.sh   zip + dmg + checksums for a GitHub release
Scripts/install.sh           one-command verified installer
Scripts/make-icon.sh         regenerates AppIcon.icns from the logo with a rounded mask
.github/workflows/release.yml  builds and publishes a release on every v* tag
```

- Coordinates are normalized `0...1` with **y pointing up** everywhere (touch samples, zones, overlay, recorder).
- `ControlPadController` consumes normalized frames from `MTReader.onTouches` and dispatches through `ActionRouter`; it never executes actions directly.
- `CGEvent.tapCreate` suppresses mouse events only while Control is down (`shouldSuppressMouseEvents()` returns `ControlPadController.trackpadFingerActive`), so an external mouse is unaffected when the trackpad is idle.

## License

MIT — see [LICENSE](LICENSE). Free to use, modify and share.

---

# Türkçe

<img src="docs/app-icon.png" width="112" align="right" alt="ControlTrackpad uygulama simgesi" />

[English](#controltrackpad) · **Türkçe** · [İndir](https://github.com/caganaydinoglu/controltrackpad/releases/latest)

**Ücretsiz ve açık kaynak yazılım (MIT).** **Control (⌃)** tuşunu basılı tutarken MacBook'un dahili trackpad'ini çok bölgeli bir kontrol yüzeyine dönüştüren, hafif ve pil dostu menü çubuğu uygulaması. macOS 13+ için Swift, SwiftUI ve AppKit ile yazılmıştır. Geliştirici: **Çağan Aydınoğlu** ([@caganaydinoglu](https://github.com/caganaydinoglu)).

> **Özel API ve dağıtım uyarısı**
> ControlTrackpad, parmak başına ham veriyi Apple'ın özel `MultitouchSupport.framework` çerçevesinden (`dlopen` ile çalışma zamanında) okur ve Apple Silicon'da parlaklık için özel `DisplayServices` API'lerini kullanır. Bu nedenle **Mac App Store'a uygun değildir**; yerelde derlenip imzalanmalıdır (ya da bu deponun sürümlerinden indirilmelidir). Bu özel arayüzler resmî olarak desteklenmez ve gelecekteki macOS sürümlerinde değişebilir.

## Tek adımda kurulum

Terminal'e şunu yapıştırın — en son sürümü indirir, SHA-256 sağlamasını doğrular, `ControlTrackpad.app`'i `/Applications` içine kurar ve açar:

```bash
curl -fsSL https://github.com/caganaydinoglu/controltrackpad/releases/latest/download/install.sh | bash
```

Elle kurmayı tercih ederseniz [en son sürüm](https://github.com/caganaydinoglu/controltrackpad/releases/latest) sayfasında:

- **DMG** — `ControlTrackpad.dmg` dosyasını açın, **ControlTrackpad**'i *Applications* üzerine sürükleyin, Launchpad'den başlatın.
- **ZIP** — `ControlTrackpad-<sürüm>.zip` dosyasını açıp uygulamayı *Applications* içine taşıyın.
- Uygulama ad-hoc imzalı (notarize değil) olduğundan macOS ilk açılışta onay isteyebilir: uygulamaya sağ tık → **Open** ya da Sistem Ayarları → Gizlilik ve Güvenlik → **Open Anyway**. Yukarıdaki `install.sh` indirme karantinasını sizin için kaldırır.

Açtıktan sonra aşağıdaki iki izni verin; Giriş İzleme izni beklemede kaldıysa uygulamayı yeniden başlatın.

## Ekran görüntüleri

**Native Liquid Glass HUD** — ses ve parlaklık, cam kapsül içinde 16 segmentli seviye çubuğu gösterir; açık ve koyu görünüme uyum sağlar.

| Açık | Koyu |
| --- | --- |
| ![HUD açık](docs/hud-light.png) | ![HUD koyu](docs/hud-dark.png) |

**Bölge rehberi katmanı** — trackpad bölgelerinin, üst çubuk yuvalarının ve canlı hareket izinin ekran üstü haritası.

| Açık | Koyu |
| --- | --- |
| ![Rehber açık](docs/guide-light.png) | ![Rehber koyu](docs/guide-dark.png) |

**Ayarlar** — canlı bölge önizlemeli eşikler, üst çubuk yuvaları, hareket şekilleri, izinler ve hakkında.

| Bölgeler | Genel (Türkçe) |
| --- | --- |
| ![Bölgeler sekmesi](docs/settings.png) | ![Genel sekmesi](docs/general-tr.png) |

**Üst çubuk yuvaları**

![Üst çubuk sekmesi](docs/topbar.png)

## Özellikler

- **Sağ kenar** — ses seviyesini değiştirmek için dikey sürükleyin (CoreAudio), native cam HUD eşlik eder.
- **Sol kenar** — ekran parlaklığını değiştirmek için dikey sürükleyin (özel DisplayServices, yedek olarak CoreGraphics).
- **Üst kenar** — 5 yuvalı kısayol çubuğu: bir yuvanın üzerinde bekleyerek önizleyin, bekleme süresi dolunca eylemi çalışsın (uygulamalar, kısayollar, kabuk komutları, hazır eylemler).
- **Alt kenar** — medya araması için yatay sürükleyin (donanım ileri / geri sarma tuşları).
- **Merkez** — `$1 Unistroke` hareketleri çizin: hazır şekiller (daire, onay işareti, V, L) ve herhangi bir eyleme bağlanabilen kendi kaydettiğiniz şekiller.
- **Dokunsal geri bildirim (haptik)** — ses veya parlaklık kaydırırken her 1/16 kademede bir yumuşak tık (5 kademe = 5 ayrı tık), üst çubuk yuvaları arasında geçerken ya da şekil tanındığında hafif bir kavrama, eylem çalıştığında kısa bir dokunuş. Ayarlar'dan kapatılabilir.
- **İngilizce ve Türkçe arayüz** — arayüz varsayılan olarak sistem dilini izler; Ayarlar → Genel → Dil ile Sistem, English veya Türkçe seçilebilir.
- **İmleç bastırma** — Control basılıyken ve trackpad'de parmak varken trackpad'den gelen imleç hareketleri ve tıklamalar bir event tap ile yutulur; harici fare çalışmaya devam eder.
- **Native HUD** — Liquid Glass kart (`macOS 26+` üzerinde `NSGlassEffectView`), SF Symbols ve sistem tarzı seviye çubuğu; ses/parlaklık HUD'u gibi sağ üstte konumlanır.
- **Güvenlik ağı** — her çıkış yolu (Control'ün bırakılması, uyku, kapatma, SIGINT/SIGTERM/SIGHUP) imleci geri yükler ve durumu sıfırlar; event tap ve trackpad okuyucu uykudan uyanınca otomatik olarak yeniden devreye girer; özelliğin ana açma/kapama anahtarı vardır.
- **Bölge rehberi katmanı** — açılıp kapatılabilen ekran üstü gösterim; etkin bölgeleri, yuva çiplerini, canlı çizim izini ve değer göstergelerini gösterir.
- **Kurulum yardımı** — Ayarlar'da Erişilebilirlik ve Giriş İzleme durumu, Sistem Ayarları'na doğrudan bağlantılarla.
- **Dock simgesi yok** — menü çubuğu öğesiyle erişim uygulaması (`LSUIElement`) olarak çalışır.

## Pil ve kaynak kullanımı

ControlTrackpad boştayken pratikte hiç kaynak tüketmez:

- **Trackpad okuyucu istek üzerine çalışır.** MultitouchSupport cihaz akışı Control basılınca başlar, Control bırakılınca durur; dinlenirken hiçbir dokunma geri çağrısı çalışmaz.
- **Event tap ikiye ayrıldı.** Boştayken yalnızca değiştirici tuş değişikliklerini dinleyen küçük bir tap çalışır; imleç hareketini gören fare tap'i yalnızca Control basılıyken oluşturulur ve bırakılınca hemen kaldırılır.
- **Anket (polling) zamanlayıcısı yok.** Ayar değişiklikleri 3 saniyelik zamanlayıcı yerine Combine ile gelir; uyku/uyanış `NSWorkspace` bildirimlerini kullanır. Tek zamanlayıcılar Erişilebilirlik eksikken kısa süreli yeniden denemeler ve trackpad bulununca duran izin yoklamasıdır.
- **Arka plan ajanı, launch daemon, ağ çağrısı veya telemetri yoktur.** Control'e basmadığınız sürece uygulama sessizdir.
- **Tembel arayüz.** HUD paneli bir kez oluşturulup yeniden kullanılır; rehber katmanı yalnızca hareket sırasında ya da rehber açıkken çizilir.

## Güvenlik ve gizlilik

- **Ücretsiz ve açık kaynak (MIT).** Her satır bu depoda; isterseniz kendiniz derleyin (`Scripts/build-app.sh`).
- **Ağ erişimi, analitik, telemetri, çökme raporu yok.** Hiçbir veri Mac'inizden çıkmaz.
- **Ayrıcalıklı yardımcı, root, arka plan daemon'ı yok.** Her şey tek bir menü çubuğu uygulaması içinde kullanıcı olarak çalışır.
- **Asgari izinler.** Yalnızca Erişilebilirlik (event tap ve sentezlenen kısayollar) ve Giriş İzleme (ham trackpad verisi). Ayarlar yerelde `UserDefaults` içinde tutulur; kişisel veri toplanmaz veya yüklenmez.
- **Olay bastırma dar kapsamlıdır.** Fare olayları yalnızca Control basılıyken *ve* dahili trackpad'de parmak varken yutulur; trackpad boştayken harici fare etkilenmez. `FailSafe` uyku, çıkış ve sinyallerde tap'leri her zaman kaldırır ve durumu sıfırlar.
- **Hardened runtime.** `.app` hardened runtime ile imzalanır (`codesign --options runtime`); ücretli dağıtım sertifikası olmadığı için ad-hoc imza kullanılır.
- **Yalnızca kullanıcı tanımlı eylemler.** Kabuk komutları, kısayollar ve uygulama açma yalnızca Ayarlar'da sizin tanımladığınızı çalıştırır — uygulama uzaktan girdi çalıştırmaz. Yeniden başlatma yardımcısı uygulama yolunu konum argümanı olarak geçirir (kabuk içine gömme yok).
- **Doğrulanmış indirme.** Kurulum betiği arşivin SHA-256'sını aynı sürümdeki `checksums.txt` ile karşılaştırmadan kurmaz; betiğin kendisi [`Scripts/install.sh`](Scripts/install.sh) dosyasında okunabilir.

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

Evrensel (arm64 + x86_64) derleme ve sürüm paketleme:

```bash
CONTROLTRACKPAD_UNIVERSAL=1 Scripts/build-app.sh release
Scripts/package-release.sh 0.1.0     # dist/*.zip, *.dmg, checksums.txt
```

Ya da doğrudan Swift Package Manager ile:

```bash
swift build -c release
```

Derleme çıktıları depoyu temiz tutmak için `~/Library/Caches/ControlTrackpad-build` altında tutulur (`CONTROLTRACKPAD_SCRATCH` ile değiştirilebilir).

### İzinler

1. İlk açılışta Sistem Ayarları → Gizlilik ve Güvenlik → Erişilebilirlik bölümünden **Erişilebilirlik** iznini verin (uygulama istemi / doğrudan bağlantıyı açar).
2. Sistem Ayarları → Gizlilik ve Güvenlik → Giriş İzleme bölümünden **Giriş İzleme** iznini verin. Ham trackpad cihazları ancak bu izinden sonra görünür; gerekirse uygulamayı yeniden başlatın (Ayarlar → İzinler → *Restart ControlTrackpad*).

> **Ad-hoc imza uyarısı:** derleme betiği paketi ad-hoc imzalar. macOS her yeniden derlenen ikiliyi yeni bir uygulama sayar; sabit bir Developer ID / yerel sertifika kullanmadıkça izinler her derlemeden sonra yeniden verilmelidir.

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
  App/                       AppDelegate, MainController, EventTapController, FailSafe, Haptics, Localization, Haptics, Localization
  Input/                     MultitouchReader (özel çerçeve), TrackpadProbe
  Gestures/                  ControlPadController (bölge motoru), GestureClassifier, Unistroke, ControlMode
  Actions/                   ActionRouter, PresetActions, AudioController, BrightnessController, ShortcutRunner
  Settings/                  AppSettings + SwiftUI ayar sekmeleri ve penceresi
  UI/                        HUD (cam NSPanel) ve GuideOverlay (tam ekran katman)
  Permissions/               PermissionManager
Resources/Info.plist         LSUIElement paket bilgileri
Resources/AppIcon.icns       uygulama simgesi (Resources/ControlTrackpadLogo.jpeg'den üretilir)
docs/                        README ekran görüntüleri (HUD, rehber katmanı, ayarlar, ikon)
Scripts/build-app.sh         derleme + .app paketleme + hardened-runtime ad-hoc imzalama
Scripts/package-release.sh   GitHub sürümü için zip + dmg + sağlama toplamları
Scripts/install.sh           tek komutluk doğrulamalı kurulum
Scripts/make-icon.sh         logodan yuvarlak maskeli AppIcon.icns üretir
.github/workflows/release.yml  her v* etiketinde sürüm derleyip yayınlar
```

- Koordinatlar her yerde normalize `0...1` ve **y yukarı** yönlüdür (dokunma örnekleri, bölgeler, katman, kayıt aracı).
- `ControlPadController`, `MTReader.onTouches`'tan gelen normalize kareleri işler ve eylemleri `ActionRouter` üzerinden yönlendirir; eylemleri doğrudan çalıştırmaz.
- `CGEvent.tapCreate`, fare olaylarını yalnızca Control basılıyken bastırır (`shouldSuppressMouseEvents()` → `ControlPadController.trackpadFingerActive`); böylece trackpad boştayken harici fare etkilenmez.

## Lisans

MIT — ayrıntılar için [LICENSE](LICENSE). Ücretsiz kullanabilir, değiştirebilir ve paylaşabilirsiniz.
