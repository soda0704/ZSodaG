# Fixed main-menu wordmark

The single transparent phrase NORTHERN / LAB is the existing approved menu lettering, rendered in place on Windows by the existing MenuBrand Label using the Windows-installed Arial Black font. It is an indivisible 1720 ├Ч 460 PNG displayed at 430 ├Ч 115 logical pixels. It does not contain a font, font outlines, reusable glyphs, or a glyph atlas. The original two-line text is retained in the Label for accessibility, with the explicit accessible name тАЬNorthern LabтАЭ; its art does not depend on operating system fonts. The Oswald/Golos Text buttons, copy, ESC and lobby typography are unchanged. The obsolete MenuBrand entry is no longer loaded by the application theme; the original Windows source resource is retained solely for development verification.

The PNG is raster artwork created by the product, not font redistribution. See Microsoft's [font redistribution FAQ](https://learn.microsoft.com/en-gb/typography/fonts/font-faq), section тАЬCan I make a graphic file from a font and include it in a video game?тАЭ Font binaries remain on the originating Windows installation.

Captured from the existing 68 px Label, unchanged glyph and line spacing, fixed four-times resolution. Edge alpha was retained and straight RGB normalized to the original ink color to avoid a double-premultiplied halo. To review, compare the same menu position at 720p and 1080p with an isolated Windows profile and a fresh Linux profile; the wordmark is identical geometry across platforms, while edge antialiasing can differ slightly from the old dynamic renderer. Run the existing packaged menu render regression as a separate test.

Run the normal export helper (or refresh the dependency closure) before exporting from the patched checkout.
