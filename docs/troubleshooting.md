# Troubleshooting

Start with **copy diagnostics** in the menu bar, or read `~/Library/Logs/kyber/kyber.log`.

## A speaker is silent or very quiet

Each output has its own volume in macOS, applied after kyber.'s slider. The volume keys only reach the
Mac's default output, so a second speaker can sit at a few percent without you knowing. kyber. raises a
speaker below 25% (or muted) to 50% when you press play. If you lower it afterwards, its strip shows
"speaker at N%" with a **raise** button. You can also set it in Audio MIDI Setup.

## Nothing plays and the permission banner shows

macOS is blocking System Audio Recording. Choose **open settings**, allow kyber. under
Privacy & Security › Screen & System Audio Recording, then press play again.

Ad-hoc builds get a new code signature every rebuild, so macOS asks again each time. Build with
`KYBER_SIGN_IDENTITY="Apple Development: …"` to keep the grant.

## Audio is heard from the Mac too

kyber. mutes the tapped audio while it plays. If you hear it twice, kyber. probably isn't routing:
check the status says playing, and that neither speaker is the Mac's own output by mistake.

## Echo between the speakers

Bluetooth speakers have different built-in delays. Press **test**, then raise **delay** on the speaker
that clicks first until the clicks land together. Bluetooth latency can shift after a reconnect, which
is why kyber. shows "check timing" when a speaker comes back.

## Brief dropouts

The log lines `Buffer underrun — base latency raised to N ms` mean the engine added buffering after a
glitch. A few at the start are normal. Many in a row usually mean radio congestion: move to 5 GHz Wi-Fi
or bring the speakers closer.

## "audio clock jumped" in the log

Common with AirPods and other earbuds that renegotiate their link. The engine re-locks to the timeline.
If a jump is followed by an audible echo, re-check timing.
