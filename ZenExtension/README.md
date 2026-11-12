# Halo Now Playing (Zen extension)

YouTube in Zen only reports a video's length and position to macOS when you pause, so Halo's progress
bar was missing until then. This content script reports them on play, pause, seek and video change.
Runs only on youtube.com; sends nothing anywhere.

Sign (unlisted, Mozilla API keys from the Keys vault) and build the .xpi:

    keys run AMO_JWT_ISSUER AMO_JWT_SECRET -- npx --yes web-ext@8 sign --channel unlisted \
      --api-key "$AMO_JWT_ISSUER" --api-secret "$AMO_JWT_SECRET" --source-dir . --artifacts-dir dist

Bump `version` in manifest.json for every new signing. Install: drag `dist/*.xpi` onto Zen.
