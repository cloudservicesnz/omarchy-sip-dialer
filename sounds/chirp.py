"""Render a short double electronic desk-phone chirp with soft edges."""
import math, pathlib, wave, array
rate = 24000
samples = array.array('h')
for i in range(int(rate * 1.36)):
    t = i / rate
    sample = 0
    for start in (0, .68):
        x = t - start
        if not 0 <= x < .48:
            continue
        # Alternating resonant tones with a short decaying speaker tail.
        for k in range(12):
            dt = x - k * .04
            if not 0 <= dt < .060:
                continue
            f = (1480, 1975)[k % 2]
            env = min(1,dt/.0025) * math.exp(-dt*7) * min(1,(.06-dt)/.02)
            p = math.tau * f * dt
            sample += env * (.72*math.sin(p) + .19*math.sin(p/2) + .09*math.sin(2*p))
        sample *= min(1,(.48-x)/.018)
    samples.append(round(15200 * sample))
with wave.open(str(pathlib.Path(__file__).with_name("desk-chirp.wav")), "wb") as out:
    out.setparams((1,2,rate,0,"NONE","not compressed"))
    out.writeframes(samples.tobytes())
print('Peak:',max(map(abs,samples)))
