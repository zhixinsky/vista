# Third-party code

WQFiles access, container discovery, localization and core modules are vendored
unmodified from https://github.com/kolbicz/WQFiles at
`0d9c28c7e283e729b7cef4e18adcce145920dbdb`.

Copyright belongs to the upstream authors. GPL-3.0-or-later; full license in
`WQFiles/LICENSE` and `ios/LICENSE`. Its access implementation credits
Taj C (forcequit) and https://github.com/forcequitOS/worse_query.

The new CarVista Workshop source in ios/Sources is GPL-3.0-or-later.
The original repository's prebuilt IPA is not part of this new app or its build.
Corresponding source: https://github.com/zhixinsky/CarVista

NeoSpring WebKit document in Sources/RespringDocument.swift is adapted from
https://github.com/frs0n/placard/blob/7f470dd0242f9d69ea5ad17e521566487706c891/placard/NeoSpringView.swift
under GPL-3.0 (full license: ios/LICENSE). Credits: rooootdev, skadz108, neonmodder123.
Local lifecycle wrapper adds explicit triggering, timeout, background cleanup, and simulator exclusion.

## Hotd0g write channel

`Vendor/Hotd0g` is the VoiceShortcuts sandbox escape behind Drift's
Hotd0g直刷 channel, vendored from https://github.com/soci-art/Drift
(`Hotd0g/Sources/Hotd0g/`, `hotd0g.m` and `hotd0g.h`). It is derived from the
hotd0g proof of concept by Simon Münch (lostfnm),
https://github.com/lostfnm/hotd0g, GPL-3.0; the vendored copy keeps the GPL-3.0
licence in `Hotd0g/LICENSE` (same text as `ios/LICENSE`).

CarVista uses it only as a second on-device write channel: when no App Group is
available (or worse_query refuses a path), `wq_grant` in `Vendor/WQFiles` asks
the chain for one sandbox extension for that path. The CarPlay container
discovery, the cache layout, backups and verification are CarVista's own and
are shared by both channels. The version gate and the handshake probe live in
`WQAccess.m` (`wq_hotd0g_*`), not in the vendored bridge.
