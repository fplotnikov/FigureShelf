"""Run sounds: pure soft tones timed to the run clips, no noise. Same recipe as make_jump_sounds.py.
Run: python3 models/make_run_sounds.py [style]     style: patter (in the games), skip, steps
Writes sfx_run, sfx_anim_run, sfx_dino_run, sfx_dino_fly and sfx_sea_run to models/out_run/ (m4a, peaks at -18 dBFS).
Copy them to Resources/Sounds in both games. The robots' engine sounds are make_vehicle_sounds*.py."""
import os,sys
import numpy as np
import make_jump_sounds as J
J.OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),"out_run");T=4.0
fade=lambda t:min(1,.35+t/.6,max(0,(T-t)/.7))          # sets off and arrives gently

def tap(d,at,f,vol,secs=.15):
    """One padded foot: a short round "pat" that drops a little in pitch."""
    J.tone(d,at,secs,lambda u:f*(1.12-.12*np.minimum(1,u*3)),vol,.012,5,.05)
def feet(style,gap,low=1.0):
    """gap: seconds between footfalls (0.2 for most figures, 2/7 for two-legged dinosaurs)."""
    d=np.zeros(int(T*J.SR));tune=(392,440,493.88,587.33,493.88,440)
    for k in range(1,int(round(T/gap))):
        t=k*gap;v=fade(t)
        if style=="patter": tap(d,t,low*(330 if k%2 else 277),v*(1 if k%2 else .8))
        elif style=="steps":
            if k%2: tap(d,t,low*220,v,.2)
        elif k%2: J.tone(d,t,.42,lambda u,f=tune[k//2%6]:0*u+low*f,v,.012,5)
    return d
def make(style):
    S={};S["run"]=S["anim_run"]=feet(style,.2);S["dino_run"]=feet(style,2/7,.62)
    s=np.zeros(int(T*J.SR))                             # swimming: a slow glide for each sway, now and then a drop
    for k in range(4): J.tone(s,.05+k*.95,.95,lambda u:230+75*np.sin(np.pi*u),.8*fade(k*.95+.4),.25,.4,.04)
    for t in (.9,1.85,2.8): J.bloop(s,t,300,.45)
    S["sea_run"]=s
    f=np.zeros(int(T*J.SR))                             # flying: a glide per wing beat, long and quiet while it soars
    for t,v in ((.05,.8),(.75,1),(3.1,.7)): J.tone(f,t,.7,lambda u:190+110*np.sin(np.pi*u),v,.15,.8,.04)
    J.tone(f,1.45,1.65,lambda u:240+60*np.sin(np.pi*u),.6,.4,.3,.04)
    S["dino_fly"]=f
    return S
def save(n,a): return J.save(n,a,-18)
if __name__=="__main__":
    for n,a in make(sys.argv[1] if len(sys.argv)>1 else "patter").items(): os.remove(save(n,a));print(n)
