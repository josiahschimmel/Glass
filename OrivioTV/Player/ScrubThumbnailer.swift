// Intentionally empty. Scrub previews read `OrivioCache/scrub`, which nothing
// has written since AetherEngine's background scrub previews were turned off
// (`generatesBackgroundScrubPreviews = false`), so the reader and the folder
// were removed in 0.20; the launch sweep deletes the old folder. Deleting this
// file needs a project file edit, left for the next pbxproj change.
