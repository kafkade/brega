# brega brand files

These are brega's name, mark, and icons. They are generated files: kafkade draws them in
its private brand repository and copies them in here. Don't edit them in this repository;
ask the maintainer for a change to the mark. CI checks every file against
[`SHA256SUMS`](SHA256SUMS).

The mark is the ember dot, then an arrow: you are here, this is next. Both are cut from
paper on brega's signal-yellow tile.

## What the files are

| Folder | Files |
| --- | --- |
| `assets/` | `brega-icon-{light,dark,tinted}.svg`: the icon on its rounded tile, for documents, websites, and presentations; `brega-glyph.svg`: the single-colour mark; `brega-wordmark.svg`: the name alone; `brega-lockup-horizontal-{paper,night,yellow}.svg` and `brega-lockup-stacked-{paper,night}.svg`: mark and name together, for light, dark, and signal-yellow backgrounds |
| `assets/app-icon/` | `brega.icon`: the Icon Composer document the app uses, with flat layers for light, dark, tinted, and clear (the system adds the light and shadows); `brega-appicon-{light,dark,tinted}-1024.svg` and `.png`: 1024 px full-bleed masters with the shadows drawn in, for the web and older asset catalogs; `layers/`: the arrow and the dot as separate layers, back to front |
| `social/` | `banner-github-1280x640.svg` and `.png`: the repository's social preview |
| `SHA256SUMS` | The checksum of every file above |

## Using the logo

Do:

- write the name in lowercase: **brega**;
- use the files as they are, with the lockup that suits the background;
- keep at least one dot diameter clear around the icon and any lockup.

Don't:

- fill, double, or rotate the arrow, or swap its colour with the dot's;
- recolour the mark or the ember dot;
- put the light icon on a signal-yellow background (use the dark icon, as the yellow lockup does);
- stretch, rotate, mirror, outline, or add effects to any file;
- set the wordmark in another typeface, in capitals, or with a capital B;
- use another kafkade app's colour as brega's tile;
- use the name or logo to suggest that kafkade made or endorses something it didn't.

The code is licensed AGPL-3.0-only; the name, mark, wordmark, lockups, and app icon
aren't part of that licence. [`TRADEMARKS.md`](../TRADEMARKS.md) says how they may be used.
