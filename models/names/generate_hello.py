"""The wave sounds: a spoken hello (Heart, Kokoro-82M, Apache-2.0) and a soft two-note chime made in code.
Run: HF_HUB_OFFLINE=1 ~/.local/share/uv/tools/mlx-audio/bin/python generate_hello.py
Writes out/sfx_hello_*.m4a, soft start and end, peaks at -13.5 dBFS or lower."""
import os,subprocess,numpy as np,soundfile as sf
from mlx_audio.tts.utils import load_model
O=os.path.join(os.path.dirname(os.path.abspath(__file__)),"out");os.makedirs(O,exist_ok=True)
def save(n,a,peak=-13.5):
    a=a*min(1,10**(peak/20)/abs(a).max());a[:480]*=np.linspace(0,1,480);a[-1200:]*=np.linspace(1,0,1200)
    w=f"{O}/{n}.wav";sf.write(w,a,24000)
    subprocess.run(["afconvert","-f","m4af","-d","aac","-b","48000",w,f"{O}/sfx_hello_{n}.m4a"],check=True)
    subprocess.run(["ffmpeg","-y","-loglevel","error","-i",w,"-b:a","48k",f"{O}/{n}.mp3"],check=True)
    print(n,round(len(a)/24000,2),"peak",round(20*np.log10(abs(a).max()),1))
m=load_model("mlx-community/Kokoro-82M-bf16")
for n,t in {"heart":"Hello!","hi":"Hi!","hithere":"Hi there!"}.items():
    a=np.concatenate([np.array(x.audio).reshape(-1) for x in m.generate(t,voice="af_heart",speed=.85,lang_code="a")]).astype("float64")
    e=np.sqrt(np.convolve(a**2,np.ones(240)/240,"same"));on=np.where(e>.012*e.max())[0];a=a[max(0,on[0]-1200):on[-1]+2400]
    e=np.sqrt(np.convolve(a**2,np.ones(1200)/1200,"same"));save(n,a*10**(-27/20)/np.sqrt((a[e>.1*e.max()]**2).mean()))
t=np.arange(int(1.6*24000))/24000;c=np.zeros_like(t)
for s,f in ((0,392.0),(.28,523.25)):   # G then C, like a small marimba bell
    u=np.clip(t-s,0,None);c+=(t>=s)*np.minimum(1,u/.015)*np.exp(-u*3.6)*(np.sin(2*np.pi*f*u)+.15*np.exp(-u*6)*np.sin(4*np.pi*f*u))
save("chime",c*np.minimum(1,(1.6-t)/.3),-17)
