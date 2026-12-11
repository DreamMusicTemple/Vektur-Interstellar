import struct, math, sys
sr=int(sys.argv[1]); secs=float(sys.argv[2]); out=sys.argv[3]
n=int(sr*secs); s=12345
buf=bytearray()
freqs=[220.0,277.18,329.63,440.0]
for i in range(n):
    t=i/sr
    s=(s*1103515245+12345)&0x7fffffff
    noise=(s/0x7fffffff-0.5)*0.02
    env=0.6+0.4*math.sin(2*math.pi*0.25*t)
    x=sum(math.sin(2*math.pi*f*t)*0.12 for f in freqs)*env+noise
    # chord change every 4 s
    if int(t/4)%2==1: x=sum(math.sin(2*math.pi*f*t*1.3348)*0.12 for f in freqs)*env+noise
    l=x; r=x*0.9
    buf+=struct.pack('<ff',l,r)
open(out,'wb').write(buf)
