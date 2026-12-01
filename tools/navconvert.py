# navconvert.py : turn LandSandBoat's Detour navigation meshes (xiNavmeshes, GPL-2.0) into NeoScan's
# small polygon graphs (core/nav.lua reads them). Part of NeoScan (AGPL-3.0); see NOTICE.
import struct, sys, os, math
def load(path):
    d=open(path,'rb').read()
    magic,ver,ntiles=struct.unpack_from('<iii',d,0)
    assert magic==0x4D534554, hex(magic)
    off=12+28
    tiles=[]
    for _ in range(ntiles):
        ref,size=struct.unpack_from('<Ii',d,off); off+=8
        if ref==0 or size==0: break
        t=d[off:off+size]; off+=size
        h=struct.unpack_from('<15i',t,0)
        assert h[0]==0x444E4156, hex(h[0])  # 'DNAV'
        polyCount,vertCount=h[6],h[7]
        p=100
        verts=struct.unpack_from('<%df'%(vertCount*3),t,p); p+=vertCount*12
        polys=[]
        for i in range(polyCount):
            fl,=struct.unpack_from('<I',t,p)
            vs=struct.unpack_from('<6H',t,p+4); ns=struct.unpack_from('<6H',t,p+16)
            flags,nv,at=struct.unpack_from('<HBB',t,p+28)
            polys.append((vs[:nv],ns[:nv],flags,at>>6,at&0x3f))
            p+=32
        tiles.append(dict(x=h[2],y=h[3],layer=h[4],verts=verts,polys=polys))
    return tiles

def convert(path):
    tiles=load(path)
    V=[]; P=[]   # P: (verts global idx list, neis raw, tile idx, local idx)
    tile_base=[]
    for ti,t in enumerate(tiles):
        vb=len(V)//3; V.extend(t['verts'])
        pb=len(P); tile_base.append(pb)
        for li,(vs,ns,flags,typ,area) in enumerate(t['polys']):
            P.append(dict(v=[vb+v for v in vs], n=ns, typ=typ, t=ti, li=li))
    def vx(i): return V[i*3],V[i*3+1],V[i*3+2]
    links=[[] for _ in P]
    ext=[]  # external edges: (pi, a, b)
    for pi,p in enumerate(P):
        if p['typ']!=0: continue
        nv=len(p['v'])
        for j in range(nv):
            a,b=p['v'][j],p['v'][(j+1)%nv]
            nb=p['n'][j]
            if nb==0: continue
            if nb & 0x8000:
                ext.append((pi,vx(a),vx(b)))
            else:
                q=tile_base[p['t']]+nb-1
                if P[q]['typ']==0: links[pi].append((q,vx(a),vx(b)))
    # match external edges across tiles: same axis-aligned line, overlapping, near in height
    from collections import defaultdict
    buck=defaultdict(list)
    for e in ext:
        pi,a,b=e
        if abs(a[0]-b[0])<1e-3: key=('x',round(a[0],1))
        elif abs(a[2]-b[2])<1e-3: key=('z',round(a[2],1))
        else: continue
        buck[key].append(e)
    n_ext=0
    for key,es in buck.items():
        ax=2 if key[0]=='x' else 0
        for i in range(len(es)):
            pi,a,b=es[i]
            lo1,hi1=sorted((a[ax],b[ax]))
            for k in range(len(es)):
                if k==i: continue
                qi,c,d=es[k]
                if P[qi]['t']==P[pi]['t']: continue
                lo2,hi2=sorted((c[ax],d[ax]))
                lo,hi=max(lo1,lo2),min(hi1,hi2)
                if hi-lo<0.05: continue
                # heights along the overlap must be close
                def hat(p0,p1,s):
                    if abs(p1[ax]-p0[ax])<1e-6: return p0[1]
                    f=(s-p0[ax])/(p1[ax]-p0[ax]); return p0[1]+(p1[1]-p0[1])*f
                if abs(hat(a,b,lo)-hat(c,d,lo))>2.5 or abs(hat(a,b,hi)-hat(c,d,hi))>2.5: continue
                def pt(s):
                    q=list(a); q[ax]=s; q[1]=hat(a,b,s); return tuple(q)
                # keep the polygon's winding order: portal from a-side to b-side
                if a[ax]<=b[ax]: links[pi].append((qi,pt(lo),pt(hi)))
                else: links[pi].append((qi,pt(hi),pt(lo)))
                n_ext+=1
    # compact: drop off-mesh polys, renumber
    keep=[i for i,p in enumerate(P) if p['typ']==0]
    new={o:n for n,o in enumerate(keep)}
    out=bytearray()
    nv=len(V)//3
    pv=[]; pvs=[0]; ls=[]; lst=[0]; cen=[]
    for o in keep:
        p=P[o]; pv.extend(p['v']); pvs.append(len(pv))
        xs=[vx(v) for v in p['v']]
        cen.append(tuple(sum(c[k] for c in xs)/len(xs) for k in range(3)))
        for (q,a,b) in links[o]:
            if q in new: ls.append((new[q],)+a+b)
        lst.append(len(ls))
    Q=lambda f: max(-32767,min(32767,int(round(f*10))))
    small = max(nv, len(keep)+1, len(pv)+1, len(ls)+1) < 65535
    I = 'H' if small else 'I'
    out+=struct.pack('<4sIIIIIfI',b'NSNV',3,nv,len(keep),len(pv),len(ls),10.0,2 if small else 4)
    out+=struct.pack('<%dh'%len(V),*[Q(f) for f in V])
    if len(out)%4: out+=b'\0'*(4-len(out)%4)
    out+=struct.pack('<%d%s'%(len(pvs),I),*pvs)
    out+=struct.pack('<%d%s'%(len(pv),I),*pv)
    out+=struct.pack('<%d%s'%(len(lst),I),*lst)
    if len(out)%4: out+=b'\0'*(4-len(out)%4)
    for l in ls: out+=struct.pack('<I6h',l[0],*[Q(f) for f in l[1:]])
    return bytes(out), dict(V=V,keep=keep,P=P,new=new,pv=pv,pvs=pvs,ls=ls,lst=lst,cen=cen,n_ext=n_ext)


# Usage: python navconvert.py <xiNavmeshes folder> <zone_settings.sql> <output folder>
#   xiNavmeshes:       https://github.com/LandSandBoat/xiNavmeshes
#   zone_settings.sql: LandSandBoat's sql/zone_settings.sql (zone id -> name)
if __name__ == '__main__':
    import re
    src, sqlf, dst = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(dst, exist_ok=True)
    names = {}
    for line in open(sqlf):
        m = re.match(r"INSERT INTO `zone_settings` VALUES \((\d+),'[^']*',\d+,'([^']*)'\)", line)
        if m: names[int(m.group(1))] = m.group(2)
    files = set(os.listdir(src))
    n = 0
    for zid, nm in sorted(names.items()):
        f = next((c for c in (nm + '.nav', '%d.nav' % zid) if c in files), None)
        if f is None: continue
        b, _ = convert(os.path.join(src, f))
        open(os.path.join(dst, '%d.nsn' % zid), 'wb').write(b)
        n += 1
    print(n, 'zones written to', dst)
