# Rear speaker test, laptop half

Plays the rear channels Glass sends (Settings, Subtitles & Audio, Rear speaker
test) and measures how late the Sonos Arc is with the laptop's microphone.
Windows x64, one file, no installer. For this branch only.

- `./build.sh OUT` runs the tests on Linux and cross-compiles `Glass Rear Speaker Test.exe`.
- `wire.h`: the messages. `RearSpeakerWire.swift` in GlassCore is the other end; both test the same bytes.
- `timing.h`: clock matching, sound card clocks, the player's timeline, the film's audio.
- `measure.h`: finding the delay (whitened cross-correlation) and whether to believe it.
- `engine.h`: playing the rears, the measuring routine, the table and the verdict.
- `main.cpp`, `page.h`: sockets, sound card (miniaudio, WASAPI), the page on 127.0.0.1.
- `tests.cpp`: a simulated Apple TV, Arc, room and network where the true delay is known.
- `HOW-TO.txt`: the steps at home, sent with the program.
- `phone_check.py`: reads a phone recording of the phone check and says how far off the rears were in each half of it, without using anything the laptop measured. It wants the program's saved report too, and passes only when both say so. `test_phone_check.py` is its test.
- `test_connection.py`: how soon the program notices a lost connection.
- `fake_apple_tv.cpp`: a stand-in for Glass on a real network, playing a late "Arc".

How the delay is found: Glass sends the front channels' sound and, ten times a
second, where the player is on the Apple TV's clock. The laptop matches that
clock to its own with ping round trips, works out what the front should have
sounded like at the mic with no delay, and slides that along the recording.
Four chirps first measure the laptop's own speaker-to-mic delay. The rears are
sent the Arc's delay minus that one after the player's clock, so the mic's own
delay, which is in both, cancels.
