# Halo Now Playing (Zen extension)

YouTube in Zen only reports a video's length and position to macOS when you pause, so Halo's progress
bar was missing until then. This content script reports them on play, pause, seek and video change.
Runs only on youtube.com; sends nothing anywhere.

Sign (unlisted, Mozilla API keys from 1Password: Personal vault, "Halo · Mozilla Add-ons") and build
the .xpi. `op run` resolves the references, web-ext reads them from the environment:

    WEB_EXT_API_KEY=op://Personal/4vpzpe3y4jrzlym7szgvzzjoai/jwt_issuer \
    WEB_EXT_API_SECRET=op://Personal/4vpzpe3y4jrzlym7szgvzzjoai/jwt_secret \
      op run -- npx --yes web-ext@8 sign --channel unlisted --source-dir . --artifacts-dir dist

Bump `version` in manifest.json for every new signing. Install: drag `dist/*.xpi` onto Zen.
