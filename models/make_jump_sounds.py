"""Jump sounds: pure soft tones timed to the jump clips, no noise. Needs numpy; macOS afconvert.
Run: python3 models/make_jump_sounds.py [style]     style: boing (in the games), notes, slide
Writes sfx_jump, sfx_anim_jump, sfx_dino_jump and sfx_sea_jump to models/out_jump/ (m4a, peaks at -16 dBFS).
Copy them to Resources/Sounds in both games."""
import os,subprocess,sys,wave
import numpy as np
SR=44100;OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),"out_jump")

def tone(d,at,secs,f,vol=1.0,attack=.02,decay=3.0,second=.12):
    """Adds a tone at `at` seconds. f: a function of 0...1 that gives the pitch in Hz."""
    n=int(secs*SR);u=np.arange(n)/n;ph=2*np.pi*np.cumsum(f(u))/SR
    env=np.minimum(1,u*secs/attack)*np.exp(-decay*u)*np.minimum(1,(1-u)*secs/.05)
    i=int(at*SR);n=min(n,len(d)-i);d[i:i+n]+=(vol*env*(np.sin(ph)+second*np.sin(2*ph)))[:n]
ease=lambda u:u*u*(3-2*u)
def boing(d,up,land,low=1.0):
    """A rounded "boop" that rises with the take-off, then a soft low "tum" on landing."""
    tone(d,up,.36,lambda u:low*(300+260*ease(np.minimum(1,u*1.5))),1,.025,2.2)
    tone(d,land,.24,lambda u:low*(175-45*u),.75,.012,4.5,.05)
def notes(d,up,land,low=1.0,k=0):
    tone(d,up,.6,lambda u:0*u+low*(392,493.88,587.33)[k],1,.012,5)
def slide(d,up,land,low=1.0):
    """The pitch follows the body: up, over the top, down."""
    tone(d,up,land-up+.1,lambda u:low*(300+230*np.sin(np.pi*np.minimum(1,u))),1,.05,.6)
def bloop(d,at,f=240,vol=.8):
    tone(d,at,.2,lambda u:f*(1+1.3*u**2),vol,.015,2.5,.05)

def make(style):
    fn={"boing":boing,"notes":notes,"slide":slide}[style];S={}
    j=np.zeros(int(2.4*SR))
    for h in range(3): fn(j,h*.8+.176,h*.8+.576,**({"k":h} if style=="notes" else {}))
    S["jump"]=S["anim_jump"]=j
    d=np.zeros(int(2.4*SR));fn(d,.77,1.49,low=.72);S["dino_jump"]=d          # one heavier jump
    s=np.zeros(int(2.4*SR));slide(s,.6,1.75,low=.85);bloop(s,1.8);bloop(s,1.98,330,.5);S["sea_jump"]=s   # one long leap, two water drops
    return S
def save(name,a,peak=-16):
    a=a*10**(peak/20)/abs(a).max();os.makedirs(OUT,exist_ok=True);w=f"{OUT}/sfx_{name}.wav"
    with wave.open(w,"wb") as f: f.setnchannels(1);f.setsampwidth(2);f.setframerate(SR);f.writeframes((a*32767).astype("<i2").tobytes())
    subprocess.run(["afconvert","-f","m4af","-d","aac","-b","64000",w,w[:-3]+"m4a"],check=True);return w
if __name__=="__main__":
    for n,a in make(sys.argv[1] if len(sys.argv)>1 else "boing").items(): os.remove(save(n,a));print(n)
