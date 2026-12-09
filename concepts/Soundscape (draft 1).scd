(
s = Server.default;

s.waitForBoot({
    Routine({

        // ============ SETTINGS ====================================
        ~soundFolder = "/Users/yanlin/Documents/projects/SuperMesh/concepts/sounds/";
        // folder where your .wav files live (keep the slash at the end)

        ~flipX = 1;   // set to -1 if left/right feels mirrored
        ~flipZ = 1;   // set to -1 if top/bottom feels swapped

        ~moveMin = 0.1;     // how fast you must move before leaves start
        ~moveRange = 0.6;   // how much faster until leaves are at full volume

        ~buffer = 0.15;       // how far past a square's edge you must go before its sound switches off
        ~thunderGap = 5;      // minimum seconds between thunder strikes
        ~cellOn = ();         // remembers which squares you're currently "in"
        ~lastThunder = -100;  // time of the last thunder strike

        ~vol = (            // volume of each sound, 0 to 1
            birds: 0.6, leaves: 0.5, rain: 0.5, drips: 0.5, waterfall: 0.7,
            waves: 0.6, wind: 0.7, thunder: 0.8, mist: 0.10
        );

        if(~loop.notNil, { ~loop.stop });
        // if you re-run the script, stop the old update loop first


        // ============ LOAD THE SOUND FILES ============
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
        ~files[\birds]     = ~load.value("BirdsChirping.wav");
        ~files[\leaves]    = ~load.value("Leaves.wav");
        ~files[\rain]      = ~load.value("RainSound.wav");
        ~files[\drips]     = ~load.value("WaterDrip(slow).wav");
        ~files[\waterfall] = ~load.value("Waterfall.wav");
        ~files[\waves]     = ~load.value("Waves.wav");
        ~files[\wind]      = ~load.value("Wind(loopable).wav");
        ~files[\thunder]   = ~load.value("Lightning.wav");


        // ============ SOUND BLUEPRINTS ===================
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
            var ebb = LFNoise1.kr(0.08).range(0.2, 1);
            // slow volume drift, so it ebbs up and down
            var drift = LFNoise1.kr(0.05).range(3500, 7000);
            // brightness slowly wanders in a high range
            sig = LPF.ar(sig, drift);
            // rounds off the harshest top end
            sig = HPF.ar(sig, 1500);
            // cuts the low and mid body, leaving a thin, airy sound
            Out.ar(out, sig * ebb * amp);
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


        // ============ START THE SOUNDS ============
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
        // saved in ~mist so you can tweak it live with ~mist.set(\amp, 0.08)

        s.sync;


        // ============ OTHER STUFF ============
        ~near = { |pos, cx, cz, radius|
            (1 - (((pos[0] - cx).squared + (pos[1] - cz).squared).sqrt / radius)).clip(0, 1)
        };
        // closeness to a point: 1 when you're on it, 0 when you're a "radius" away or more

        ~inCell = { |key, pos, cx, cz|
            var margin = if(~cellOn[key] == true, ~buffer, 0);
            // if you're already in this square, its edges are pushed out a little
            var inside = ((pos[0] - cx).abs < (0.5 + margin))
                and: { (pos[1] - cz).abs < (0.5 + margin) };
            ~cellOn[key] = inside;
            // remember the answer for next time
            inside.binaryValue
        };
        // 1 if you're inside the square centred at (cx, cz), otherwise 0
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
            });
            ~lastThunder = SystemClock.seconds;
            // note the time, so the cooldown knows when the next strike is allowed
        };


        // ============ OSC person  ============
        ~activeID = nil;    // the one person we're following (stored as Symbol for consistent matching)
        ~pos = nil;         // their latest [x, z]
        ~hands = [0, 0];    // their latest [left, right]

        OSCdef(\scenePersonListener, { |msg, time, addr, recvPort|
            var id, x, z;
            if(msg.size >= 4, {
                // Expected: /person ID x z
                id = msg[1].asSymbol;
                x = msg[2].asFloat;
                z = msg[3].asFloat;
				("id: " ++ id ++ "x: " ++ x ++ "z: " ++ z).postln;

                if(~activeID.isNil, {
                    ~activeID = id;
                    ("Tracking ID: " ++ ~activeID).postln;
                });

                if(id == ~activeID, {
                    ~pos = [x * ~flipX, z * ~flipZ];
                });
            }, {
                "Invalid /person message".warn;
            });
        }, '/person', recvPort: NetAddr.langPort);

        OSCdef(\scenePeopleListener, { |msg, time, addr, recvPort|
            var activeIDs = msg[1..].collect({ |item| item.asSymbol });
            if(~activeID.notNil and: { activeIDs.includes(~activeID).not }, {
                ("Lost tracked ID: " ++ ~activeID).postln;
                ~activeID = nil;
                ~pos = nil;
                ~hands = [0, 0];
                ~cellOn = ();
            });
        }, '/people', recvPort: NetAddr.langPort);

        OSCdef(\sceneHandListener, { |msg, time, addr, recvPort|
            var id;
            if(msg.size >= 4, {
                // Expected: /hand ID left right
                id = msg[1].asSymbol;
                if(~activeID.notNil and: { id == ~activeID }, {
                    ~hands = [msg[2].asInteger, msg[3].asInteger];
                });
            }, {
                "Invalid /hand message".warn;
            });
        }, '/hand', recvPort: NetAddr.langPort);


        // ============ STEP 6: THE UPDATE LOOP ============
        // 20 times a second: look at where the person is, then set every volume
        ~speed = 0;
        ~prev = nil;
        ~armed = true;   // true = the next time you reach the storm centre, lightning can fire

        ~loop = Routine({
            loop {
                var pos, move, d, cliff, both;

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

                    // top-left: waterfall + drips
                    ~set.value(\waterfall, ~near.value(pos, -1.5, 1.5, 1.0));
                    // louder as you approach the corner
                    ~set.value(\drips, ~inCell.value(\tl, pos, -1, 1));
                    // drips start as soon as you step into the top-left square;

                    // top-middle, middle-left, middle-right, bottom-middle: leaves, only while moving
                    ~set.value(\leaves,
                        max(
                            max(~inCell.value(\tm, pos, 0, 1), ~inCell.value(\ml, pos, -1, 0)),
                            max(~inCell.value(\mr, pos, 1, 0), ~inCell.value(\bm, pos, 0, -1))
                        ) * move);

                    // top-right: rain, plus lightning at the centre
                    ~set.value(\rain, ~inCell.value(\tr, pos, 1, 1));
                    d = ((pos[0] - 1).squared + (pos[1] - 1).squared).sqrt;
                    if((d < 0.25) and: { ~armed } and: { (SystemClock.seconds - ~lastThunder) > ~thunderGap }, {
                        ~armed = false;
                        ~strike.value;
                    });
                    if(d > 0.5, { ~armed = true });
                    // lightning re-arms once you've stepped away from the centre

                    // bottom-left: birds, surrounding you near the flock's centre
                    ~set.value(\birds, ~near.value(pos, -1, -1, 1.0));
                    if(~sc[\birds].notNil, {
                        ~sc[\birds].set(\spread, ~near.value(pos, -1, -1, 1.0));
                    });

                    // bottom-right: waves on entry, heavy windy echo near the cliff
                    ~set.value(\waves, ~inCell.value(\br, pos, 1, -1));
                    cliff = ~near.value(pos, 1.5, -1.5, 1.5);
                    ~set.value(\wind, cliff.squared);
                    // squared so wind only gets heavy when you're close to the cliff
                    if(~sc[\wind].notNil, { ~sc[\wind].set(\echo, cliff) });

                }, {
                    // nobody in the space: everything goes quiet (mist stays)
                    ~prev = nil;
                    ~speed = 0;
                    ~hands = [0, 0];
                    ~cellOn = ();
                    [\waterfall, \drips, \leaves, \rain, \birds, \waves, \wind]
                        .do({ |k| ~set.value(k, 0) });
                });

                // both hands raised = fade everything out
                both = (~hands[0] == 1) and: { ~hands[1] == 1 };
                ~master.set(\level, if(both, 0, 1));

                0.05.wait;
            }
        }).play(SystemClock);

        "SOUNDSCAPE READY".postln;

    }).play(SystemClock);
});
)
s.quit