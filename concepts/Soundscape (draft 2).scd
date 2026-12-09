(
s = Server.default;

s.waitForBoot({
    Routine({

        //Settings of the sounds
        ~soundFolder = "/Users/sunidhitumuluru/Downloads/Sounds/";
        // folder where your .wav files live (keep the slash at the end)

        ~flipX = 1;   // set to -1 if left/right feels mirrored
        ~flipZ = 1;   // set to -1 if top/bottom feels swapped

        ~moveMin = 0.1;     // how fast you must move before leaves start
        ~moveRange = 0.6;   // how much faster until leaves are at full volume

        ~buffer = 0.15;       // how far past a square's edge you must go before its sound switches off
        ~cellOn = ();         // remembers which squares you're currently "in"

        ~stormDelay = 3;       // seconds you must stay in the rain square before lightning
        ~stormTimer = 0;       // counts how long you've been in the rain square
        ~stormDone = false;    // true once lightning has fired during this visit

        ~vol = (            // volume of each sound, 0 to 1
            birds: 0.6, leaves: 0.5, rain: 0.9, drips: 0.5, waterfall: 0.7,
            waves: 0.6, wind: 0.7, thunder: 1.0, mist: 0.15
        );

        if(~loop.notNil, { ~loop.stop });
        // if you re-run the script, stop the old update loop first


        // Loading sound files
        ~load = { |name|
            var path = ~soundFolder ++ name;
            var chans = 1;
            if(File.exists(path), {
                SoundFile.use(path, { |f| chans = f.numChannels });
                // check if the file is mono (1) or stereo (2)
                (buf: Buffer.read(s, path), chans: chans)
            }, {
                ("MISSING FILE (skipped): " ++ name).postln;
                nil
            });
        };

        ~files = ();
        ~files[\birds]     = ~load.value("Birds2.wav");
        ~files[\leaves]    = ~load.value("leaves2.wav");
        ~files[\rain]      = ~load.value("RainSound2.wav");
        ~files[\drips]     = ~load.value("drip(slow)2.wav");
        ~files[\waterfall] = ~load.value("Waterfall2.wav");
        ~files[\waves]     = ~load.value("waves2.wav");
        ~files[\wind]      = ~load.value("wind2.wav");
        ~files[\thunder]   = ~load.value("Lighting2.wav");


        // Sound Blueprints
        // Each blueprint is made twice: "1" for mono files, "2" for stereo files
        [1, 2].do({ |n|

            // plain looping sound: leaves, rain, drips, waterfall, waves
            SynthDef("loop" ++ n, { |buf, amp = 0, out = 0|
                var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), loop: 1);
                // plays the file over and over
                sig = if(n == 1, { sig ! 2 }, { sig });
                // mono files get copied to left + right
                Out.ar(out, sig * Lag.kr(amp, 1.5));
                // volume glides over 1.5 sec, so sounds fade in/out instead of clicking
            }).add;

            // wind: same as above, plus an echo/space effect that grows near the cliff
            SynthDef("wind" ++ n, { |buf, amp = 0, echo = 0, out = 0|
                var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), loop: 1);
                sig = if(n == 1, { sig ! 2 }, { sig });
                sig = sig + (DelayC.ar(sig, 1, 0.45) * 0.4 * Lag.kr(echo, 1));
                // one repeat of the wind, 0.45 sec later
                sig = FreeVerb2.ar(sig[0], sig[1], Lag.kr(echo, 1), 0.9, 0.4);
                // big open-space reverb, more of it the closer you get to the cliff
                Out.ar(out, sig * Lag.kr(amp, 1.5));
            }).add;

            // birds: three copies of the recording, started at different points and
            // spread across the speakers, so it feels like they're all around you
            SynthDef("birds" ++ n, { |buf, amp = 0, spread = 0, out = 0|
                var sigs = [0, 0.33, 0.66].collect({ |offset|
                    Mix(PlayBuf.ar(n, buf, BufRateScale.kr(buf),
                        startPos: BufFrames.kr(buf) * offset, loop: 1))
                });
                var sig = Splay.ar(sigs, Lag.kr(spread, 1));
                // spread = 0: all in the middle, spread = 1: wide around you
                Out.ar(out, sig * Lag.kr(amp, 1.5));
            }).add;

            // one-shot sound (lightning): plays once, then removes itself
            SynthDef("shot" ++ n, { |buf, amp = 1, out = 0|
                var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), doneAction: 2);
                sig = if(n == 1, { sig ! 2 }, { sig });
                Out.ar(out, sig * amp);
            }).add;
        });

        // the always-on mist: soft, high, airy noise with a slowly wandering volume
        SynthDef(\mist, { |amp = 0.15, out = 0|
            var sig = { PinkNoise.ar }.dup(2);
            // soft, natural hiss (two separate streams, one per speaker)
            var ebb = LFNoise1.kr(0.08).range(0.3, 1);
            // slow volume drift, so it ebbs up and down (never fully silent)
            var drift = LFNoise1.kr(0.05).range(3500, 7000);
            // brightness slowly wanders in a high range
            sig = LPF.ar(sig, drift);
            // rounds off the harshest top end
            sig = HPF.ar(sig, 1500);
            // cuts the low and mid body, leaving a thin, airy sound
            Out.ar(out, sig * ebb * amp * 3);
            // the * 3 is makeup gain: the filters remove most of the noise's energy
        }).add;

        // the master volume: the both-hands silence + safety limiter
        SynthDef(\sceneMaster, { |in, level = 1, out = 0|
            var sig = In.ar(in, 2);
            sig = sig * Lag.kr(level, 4);
            // level 0 or 1, glides over 4 sec = slow fade out / fade back in
            sig = Limiter.ar(sig, 0.8);
            Out.ar(out, sig);
        }).add;

        s.sync;
        "Sounds and blueprints loaded".postln;


        // Starting the sounds
        ~bus = Bus.audio(s, 2);
        // a private "mixing channel": every sound goes here first, then through the master

        ~sceneGroup = Group.head(s);
        ~masterGroup = Group.after(~sceneGroup);
        ~master = Synth(\sceneMaster, [\in, ~bus], ~masterGroup);

        ~sc = ();   // holds every running sound so we can change its volume later

        ~start = { |key, defName, file|
            if(file.notNil, {
                ~sc[key] = Synth(defName ++ file[\chans],
                    [\buf, file[\buf], \out, ~bus], ~sceneGroup);
            });
        };

        ~start.value(\birds,     "birds", ~files[\birds]);
        ~start.value(\leaves,    "loop",  ~files[\leaves]);
        ~start.value(\rain,      "loop",  ~files[\rain]);
        ~start.value(\drips,     "loop",  ~files[\drips]);
        ~start.value(\waterfall, "loop",  ~files[\waterfall]);
        ~start.value(\waves,     "loop",  ~files[\waves]);
        ~start.value(\wind,      "wind",  ~files[\wind]);
        // everything starts silent (amp = 0); the update loop below turns them up

        ~mist = Synth(\mist, [\out, ~bus, \amp, ~vol[\mist]], ~sceneGroup);
        // always on. Tweak live with ~mist.set(\amp, 0.1)

        s.sync;


        // Math/helper
        ~near = { |pos, cx, cz, radius|
            (1 - (((pos[0] - cx).squared + (pos[1] - cz).squared).sqrt / radius)).clip(0, 1)
        };
        // closeness to a point: 1 when you're on it, 0 when you're a "radius" away or more

        ~inCell = { |key, pos, cx, cz, hx, hz|
            var margin = if(~cellOn[key] == true, ~buffer, 0);
            // if you're already in this square, its edges are pushed out a little
            var inside = ((pos[0] - cx).abs < (hx + margin))
                and: { (pos[1] - cz).abs < (hz + margin) };
            ~cellOn[key] = inside;
            // remember the answer for next time
            inside.binaryValue
        };
        // 1 if you're inside the square centred at (cx, cz), otherwise 0
        // hx and hz are half the square's width and height (squares are different sizes)
        // "key" is just a name so each square can remember its own state

        ~set = { |key, amount|
            if(~sc[key].notNil, { ~sc[key].set(\amp, amount * ~vol[key]) });
        };
        // sets a sound's volume (skipped if its file is missing)

        ~strike = {
            var file = ~files[\thunder];
            if(file.notNil, {
                Synth("shot" ++ file[\chans],
                    [\buf, file[\buf], \amp, ~vol[\thunder], \out, ~bus], ~sceneGroup);
                "LIGHTNING".postln;
            }, {
                "Lightning file not loaded".postln;
            });
        };
        // plays one lightning strike (and prints so you can see it fired)


        // OSC Receiving
        ~activeID = nil;    // the one person we're following
        ~pos = nil;         // their latest [x, z]
        ~hands = [0, 0];    // their latest [left, right]

        OSCdef(\scenePerson, { |msg|
            if(msg.size >= 4, {
                if(~activeID.isNil, { ~activeID = msg[1] });
                // nobody being followed yet: the first person to appear is it
                if(msg[1] == ~activeID, {
                    ~pos = [msg[2] * ~flipX, msg[3] * ~flipZ];
                });
                // messages about anyone else are ignored
            });
        }, '/person', recvPort: NetAddr.langPort);

        OSCdef(\scenePeople, { |msg|
            if(~activeID.notNil and: { msg[1..].includes(~activeID).not }, {
                ~activeID = nil;
                ~pos = nil;
                ~hands = [0, 0];
                ~cellOn = ();
                // our person left: forget them, the next person to send data takes over
            });
        }, '/people', recvPort: NetAddr.langPort);

        OSCdef(\sceneHands, { |msg|
            var l, r, new;
            if(msg.size >= 4, {
                l = if((msg[2] == 1) or: { msg[2] == true }, 1, 0);
                r = if((msg[3] == 1) or: { msg[3] == true }, 1, 0);
                // accepts 1/0 or true/false
                new = [l, r];
                if(new != ~hands, { ("HANDS " ++ new).postln });
                // prints only when the hands change, so you can see messages arriving
                ~hands = new;
            }, {
                ("Unexpected /hand message: " ++ msg).postln;
            });
            // no ID check: we only follow one person, so any hand message counts
        }, '/hand', recvPort: NetAddr.langPort);


        // Updating the loop
        // 20 times a second: look at where the person is, then set every volume
        ~speed = 0;
        ~prev = nil;

        ~loop = Routine({
            loop {
                var pos, move, storm, cliff, both;

                pos = ~pos;   // just the one person's position (or nil if nobody)

                if(pos.notNil, {

                    // how fast the person is moving (smoothed so jitter doesn't count)
                    if(~prev.notNil, {
                        ~speed = (~speed * 0.8)
                            + (((pos - ~prev).squared.sum.sqrt / 0.05) * 0.2);
                    });
                    ~prev = pos;
                    move = ((~speed - ~moveMin) / ~moveRange).clip(0, 1);
                    // 0 = standing still, 1 = walking briskly

                    // top-left: drips start on entry, waterfall builds toward the corner
                    ~set.value(\waterfall, ~near.value(pos, -1.13, 1.59, 1.0));
                    // louder as you approach the corner (-1.13, 1.59)
                    ~set.value(\drips, ~inCell.value(\tl, pos, -0.77, 1.0, 0.36, 0.59));

                    // top-middle, middle-left, middle-right, bottom-middle: leaves, only while moving
                    ~set.value(\leaves,
                        max(
                            max(~inCell.value(\tm, pos, -0.77, 0, 0.36, 0.41),
                                ~inCell.value(\ml, pos, 0, 1.0, 0.41, 0.59)),
                            max(~inCell.value(\mr, pos, 0, -1.035, 0.41, 0.625),
                                ~inCell.value(\bm, pos, 1.155, 0, 0.745, 0.41))
                        ) * move);

                    // storm area: heavy rain on entry, lightning once after 3 seconds
                    // centre (-1.8, 1.0), half-width 0.5, half-height 0.5
                    // = x from -2.3 to -1.3, z from 0.5 to 1.5
                    storm = ~inCell.value(\tr, pos, -1.8, 1.0, 0.5, 0.5);
                    ~set.value(\rain, storm);
                    if(storm == 1, { ~stormTimer = ~stormTimer + 0.05 }, { ~stormTimer = 0 });
                    // the loop runs every 0.05 sec, so this counts seconds spent in the square
                    if((~stormTimer >= ~stormDelay) and: { ~stormDone.not }, {
                        ~stormDone = true;
                        ~strike.value;
                    });
                    if(storm == 0, { ~stormDone = false });
                    // leaving the square resets both the timer and the "already fired" flag

                    // bottom-left: birds, surrounding you near the flock's centre (1.155, 1.0)
                    ~set.value(\birds, ~near.value(pos, 1.155, 1.0, 1.0));
                    if(~sc[\birds].notNil, {
                        ~sc[\birds].set(\spread, ~near.value(pos, 1.155, 1.0, 1.0));
                    });

                    // bottom-right: waves on entry, heavy windy echo near the cliff corner (1.90, -1.66)
                    ~set.value(\waves, ~inCell.value(\br, pos, 1.155, -1.035, 0.745, 0.625));
                    cliff = ~near.value(pos, 1.90, -1.66, 1.5);
                    ~set.value(\wind, cliff.squared);
                    // squared so wind only gets heavy when you're close to the cliff
                    if(~sc[\wind].notNil, { ~sc[\wind].set(\echo, cliff) });

                }, {
                    // nobody in the space: everything goes quiet (mist stays)
                    ~prev = nil;
                    ~speed = 0;
                    ~cellOn = ();
                    ~stormTimer = 0;
                    ~stormDone = false;
                    [\waterfall, \drips, \leaves, \rain, \birds, \waves, \wind]
                        .do({ |k| ~set.value(k, 0) });
                });

                // both hands raised = fade everything out (including the mist)
                both = (~hands[0] == 1) and: { ~hands[1] == 1 };
                ~master.set(\level, if(both, 0, 1));

                0.05.wait;
            }
        }).play(SystemClock);

        "SOUNDSCAPE READY".postln;

    }).play(SystemClock);
});
)
