"""Every figure's name in the Heart voice (af_heart, Kokoro-82M, Apache-2.0), for both games.
Run: HF_HUB_OFFLINE=1 ~/.local/share/uv/tools/mlx-audio/bin/python generate_heart.py
Writes out/name_<figure>.m4a (copy them to Resources/Sounds in both games), trimmed, soft start and end, peaks at -13 dBFS or lower."""
import os,subprocess,sys,numpy as np,soundfile as sf
from mlx_audio.tts.utils import load_model
from names import names
O=os.path.join(os.path.dirname(os.path.abspath(__file__)),"out");os.makedirs(O,exist_ok=True)
# Where the model's own guess is wrong.
SAY={"parasaurolophus":"pˌæɹəsɔɹˈɑləfəs","dunewisp":"dˈunwˌɪsp","brachiosaurus":"bɹˌAkiəsˈɔɹəs","spinosaurus":"spˌInəsˈɔɹəs",
 "carnotaurus":"kˌɑɹnətˈɔɹəs","therizinosaurus":"θˌɛɹəzˌɪnəsˈɔɹəs","dilophosaurus":"dIlˌOfəsˈɔɹəs","capybara":"kˌæpəbˈɑɹə"}
m=load_model("mlx-community/Kokoro-82M-bf16")
only=sys.argv[1:]
for k,n in names().items():
    if only and k not in only: continue
    t=f"[{n}](/{SAY[k]}/)." if k in SAY else n+"."
    a=np.concatenate([np.array(x.audio).reshape(-1) for x in m.generate(t,voice="af_heart",speed=.85,lang_code="a")]).astype("float64")
    e=np.sqrt(np.convolve(a**2,np.ones(240)/240,"same"));on=np.where(e>.012*e.max())[0]
    a=a[max(0,on[0]-1200):on[-1]+2400]
    e=np.sqrt(np.convolve(a**2,np.ones(1200)/1200,"same"));a*=10**(-27/20)/np.sqrt((a[e>.1*e.max()]**2).mean())
    a*=min(1,10**(-13.5/20)/abs(a).max())
    a[:480]*=np.linspace(0,1,480);a[-1200:]*=np.linspace(1,0,1200)
    w=f"{O}/{k}.wav";sf.write(w,a,24000)
    subprocess.run(["afconvert","-f","m4af","-d","aac","-b","48000",w,f"{O}/name_{k}.m4a"],check=True);print(k,round(len(a)/24000,2),flush=True)
