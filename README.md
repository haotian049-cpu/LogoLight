# LogoLight

LogoLight keeps your MacBook lid logo at its steady macOS brightness by default. Turn on the effect to follow music and breathe during silence on either power source.

[中文说明](#中文说明) · [Build from source](#build-from-source) · [Compatibility](#compatibility)

## How it works

| When | What the light does |
| --- | --- |
| You open LogoLight | The lid logo uses its steady macOS lighting on either power source. |
| You connect external power while LogoLight is running | With the lid open and display awake, the logo follows the system audio and breathes during sustained silence. |
| You unplug or select **恢复常亮** (Restore steady light) | The effect ends and macOS resumes control of the lid logo. |
| You select **呼吸** (Breathe) on battery | The logo breathes during silence and automatically follows the system audio when playback begins. |

The focus timer runs independently of the light. It defaults to 60 minutes of focus and a 10-minute break. Both durations are adjustable. The optional native Live Activity adds timer controls on supported systems. The app controls are currently in Chinese.

## Compatibility

Physical lighting requires a Mac with a controllable illuminated lid logo. The development machine is a MacBook Pro with M5 Pro (model identifier `Mac17,13`) running macOS 27.3. Earlier builds were tested on that machine for music response, breathing, and returning control to macOS. Compatibility with other models is unverified. Lighting runs with the lid open and display awake.

Build 256 passed 331 automated tests and simulated lighting and window checks. Battery-powered music response and steady lighting were verified on the development Mac. Charger transitions and battery consumption still need physical measurements. The app uses private CoreBrightness interfaces, so macOS updates can affect compatibility.

## Build from source

The current preview is available as source. Use a Mac with Swift 6 and Apple's macOS build tools. Run these commands from the repository root.

```sh
make test
make app
```

This creates a locally signed app at `build/LogoLight.app`. On a compatible Mac, open it with `open build/LogoLight.app`. Music response uses macOS system-audio recording permission and processes audio levels on the device.

To explore the interface with simulated lighting, quit any running copy and launch the simulator.

```sh
LOGOLIGHT_SIMULATE=1 build/LogoLight.app/Contents/MacOS/LogoLight
```

For the optional Live Activity, select a full Xcode installation with the macOS 27.3 SDK, then build with `LOGOLIGHT_NATIVE_ACTIVITY=1 make app`. The extension targets Apple silicon and macOS 27.3 or later.

## 中文说明

LogoLight 启动时，MacBook 背盖 Logo 默认由 macOS 控制，屏幕亮起时保持常亮。运行中接上电源会开启灯效，用电池时可点 **呼吸** 手动开启。灯效开启后，安静时呼吸，音乐响起时自动律动。拔电或点 **恢复常亮** 后，Logo 回到系统原生照明。

专注计时独立运行，默认专注 60 分钟、休息 10 分钟，时长可调。开发机为 M5 Pro MacBook Pro（`Mac17,13`），运行 macOS 27.3。其他机型的背盖灯兼容性仍待验证。最新电源策略已通过自动化测试，实机插拔和耗电数据待补充。

目前可从源码构建。在仓库根目录执行 `make test` 和 `make app`，然后打开 `build/LogoLight.app`。硬件不确定时，可先按上面的模拟命令体验控制界面。

## Credits

Ark0N created the original LogoLight and its lid-light controls, including music response. This independent fork adds power-source switching, the focus timer, and optional native Live Activity controls. [Upstream LogoLight](https://github.com/Ark0N/LogoLight) · [MIT license](LICENSE)
