"""Dışa aktarılabilir (ONNX / Core ML) yeniden yazımlar. Ağırlıklar özgün PyTorch modüllerinden paylaşılır;
yalnızca kontrol akışı ve desteklenmeyen işlemler (SDPA maskesi, karmaşık sayılar, irfft/fold, advanced indexing,
torch.multinomial) dışa aktarmaya uygun biçimde yeniden yazılmıştır. Matematik özgün koddakiyle aynıdır."""
import math, torch, torch.nn.functional as F
from torch import nn

# ---------------------------------------------------------------- ortak
def rope_t(x, positions):
    """x [..., t, d], positions [t] -> özgün rope() ile aynı (yarı-bölme biçimi)."""
    half = x.shape[-1] // 2
    freqs = 10000 ** (-torch.arange(half, dtype=torch.float32) / half)
    ang = positions[:, None].float() * freqs[None]
    c, s = ang.cos(), ang.sin()
    a, b = x[..., :half], x[..., half:]
    return torch.cat([a * c - b * s, a * s + b * c], dim=-1)

def attn(q, k, v, add_mask):
    d = q.shape[-1]
    w = torch.matmul(q, k.transpose(-1, -2)) * (1.0 / math.sqrt(d))
    if add_mask is not None:
        w = w + add_mask
    return torch.matmul(w.softmax(-1), v)

def digit_embed(de, codes, level0=0):
    """DigitEmbedding.forward'un Gather tabanlı eşi. codes [N, L] int64 -> [N, dim]."""
    n = codes.shape[-1]
    nd = de.fsq.shape[0]
    rows = de.table[level0:level0 + n]                       # [L, 28, dim]
    L, R, D = rows.shape
    digits = (codes[..., None] // de.basis) % de.fsq + de.offset          # [N, L, 4]
    flat = torch.arange(L)[None, :, None] * R + digits
    return rows.reshape(L * R, D)[flat].sum(dim=(1, 2))

# ---------------------------------------------------------------- 1) prefix gömmesi
class PrefixEmbed(nn.Module):
    """voice_tokens [1,4,512] (sese özel, önceden hesaplı) + metin kimlikleri [1,L] -> [1, 4+L+1+1, 512] (SEP ve BOS dahil)."""
    def __init__(self, m):
        super().__init__(); self.m = m
    def forward(self, voice_tokens, text_ids):
        sep = torch.full_like(text_ids[:, :1], 1)
        t = self.m.text(torch.cat([text_ids, sep], 1))
        return torch.cat([voice_tokens, t, self.m.bos[None, None]], 1)

# ---------------------------------------------------------------- 2) konuşmacı (KV önbellekli)
class Talker(nn.Module):
    """x [1,t,512] gömmeleri + geçmiş KV [12,1,8,P,64] (P=0 olabilir) -> son durum h [1,512] + yeni KV.
    Hem ön-doldurma (t>1, P=0) hem tek adım (t=1) için aynı grafik."""
    def __init__(self, m):
        super().__init__(); self.st = m.talker; self.heads = m.cfg.heads
    def forward(self, x, past_k, past_v):
        b, t, c = x.shape
        P = past_k.shape[3]
        pos = torch.arange(t) + P
        keys = torch.arange(P + t)
        allowed = keys[None, :] <= pos[:, None]
        mask = torch.where(allowed, 0.0, -1e9)[None, None]
        ks, vs = [], []
        for i, blk in enumerate(self.st.blocks):
            q, k, v = blk.qkv(blk.n1(x)).view(b, t, 3, self.heads, c // self.heads).permute(2, 0, 3, 1, 4)
            q, k = rope_t(q, pos), rope_t(k, pos)
            k = torch.cat([past_k[i], k], 2); v = torch.cat([past_v[i], v], 2)
            ks.append(k); vs.append(v)
            y = attn(q, k, v, mask)
            x = x + blk.out(y.transpose(1, 2).reshape(b, t, c))
            g, val = blk.up(blk.n2(x)).chunk(2, dim=-1)
            x = x + blk.down(F.silu(g) * val)
        h = self.st.norm(x)[:, -1]
        return h, torch.stack(ks), torch.stack(vs)

# ---------------------------------------------------------------- 3) kod tahmincisi + örnekleme (kare başına bir çağrı)
class Tail(nn.Module):
    """h [1,512] + Gumbel gürültüsü -> kare [1,16] int64, eos, sonraki adımın gömmesi [1,1,512].
    Örnekleme: argmax(logits*inv_t + gumbel) (torch.multinomial ile aynı dağılım); noise=0, inv_t=1 -> açgözlü.
    Düzey-1: top-50 maskesi; düzey 2-16: top-k yok (özgün koddaki gibi)."""
    def __init__(self, m):
        super().__init__(); self.m = m
    def forward(self, h, noise_first, noise_rest, inv_t, inv_tp):
        m = self.m
        lg = m.first(h[:, None])[:, 0]                             # [1,2049]; 3B girdi -> MatMul (INT8 nicemlenebilir; 2B Linear Gemm olurdu)
        cutoff = lg.topk(50, -1).values[..., -1:]
        lg = lg.masked_fill(lg < cutoff, float("-inf"))
        first = (lg * inv_t + noise_first).argmax(-1)              # [1]
        eos = first == m.eos
        first = torch.where(first > m.cfg.codebook - 1, torch.full_like(first, m.cfg.codebook - 1), first)
        p = m.predictor
        ks = [None] * len(p.blocks); vs = [None] * len(p.blocks)
        def step(x, j):
            pos = torch.tensor([j])
            hd = m.cfg.pred_dim // m.cfg.pred_heads
            for i, blk in enumerate(p.blocks):
                q, k, v = blk.qkv(blk.n1(x)).view(1, 1, 3, blk.heads, hd).permute(2, 0, 3, 1, 4)
                q, k = rope_t(q, pos), rope_t(k, pos)
                if ks[i] is not None:
                    k = torch.cat([ks[i], k], 2); v = torch.cat([vs[i], v], 2)
                ks[i], vs[i] = k, v
                y = attn(q, k, v, None)
                x = x + blk.out(y.transpose(1, 2).reshape(1, 1, -1))
                g, val = blk.up(blk.n2(x)).chunk(2, dim=-1)
                x = x + blk.down(F.silu(g) * val)
            return p.norm(x)[:, -1]
        step(m.handoff(h[:, None]), 0)
        codes = [first]
        for j, head in enumerate(m.heads):
            emb = digit_embed(m.pred_embed, codes[-1][:, None], level0=j)
            out = step(emb[:, None], j + 1)
            codes.append((head(out[:, None])[:, 0] * inv_tp + noise_rest[j:j + 1]).argmax(-1))
        frame = torch.stack(codes, -1)                             # [1,16]
        return frame, eos, digit_embed(m.frame, frame)[:, None]

# ---------------------------------------------------------------- 4) kodek çözücü
class CodecDecoder(nn.Module):
    """codes [1,16,T] int64 -> ses [1, T*1920] float32 (24 kHz). ISTFT, irfft+fold yerine matris çarpımı + kaydırmalı toplama."""
    def __init__(self, codec):
        super().__init__()
        self.q, self.d = codec.quantizer, codec.decoder
        N, H = 960, 240
        k = torch.arange(N // 2 + 1)[:, None].double(); n = torch.arange(N)[None, :].double()
        ang = 2 * math.pi * k * n / N
        w = torch.full((N // 2 + 1, 1), 2.0, dtype=torch.double); w[0] = 1; w[-1] = 1
        # irfft: x[n] = (1/N) * sum_k w_k (Re X_k cos - Im X_k sin); DC/Nyquist'te Im yok sayılır
        cr = (w * torch.cos(ang) / N)
        ci = (-w * torch.sin(ang) / N); ci[0] = 0; ci[-1] = 0
        win = self.d.istft.window.double()
        self.register_buffer("cr", (cr * win[None]).float().T.contiguous())  # [960,481], pencere dahil
        self.register_buffer("ci", (ci * win[None]).float().T.contiguous())
        self.register_buffer("win2", win.square().float().reshape(4, 240))
    def _fsq_decode(self, codes):
        q = self.q; out = 0
        for i in range(codes.shape[1]):
            digits = (codes[:, i, None, :] // q.basis[None, :, None]) % q.levels[None, :, None]
            grid = (digits - q.levels[None, :, None] // 2).float()
            out = out + q.out[i](q._scale(grid))
        return out
    def _ola(self, f):                                            # f [B,4,240,F] -> [B,240,F+3] kaydırmalı toplama (fold eşi)
        B, _, S, Fn = f.shape
        out = 0
        for j in range(4):
            out = out + F.pad(f[:, j], (j, 3 - j))
        return out
    def forward(self, codes):
        d = self.d
        z = self._fsq_decode(codes)
        x = d.convnext(d.up(d.transformer_fwd(d.inp(z)) if hasattr(d, "transformer_fwd") else self._tf(d.inp(z))))
        mag, phase = d.head(d.norm(x.transpose(1, 2))).transpose(1, 2).chunk(2, dim=1)
        m = mag.clamp(max=12).exp()
        re, im = m * torch.cos(phase), m * torch.sin(phase)       # [B,481,F]
        fr = torch.matmul(self.cr, re) + torch.matmul(self.ci, im)   # [B,960,F]
        B, _, Fn = fr.shape
        y = self._ola(fr.reshape(B, 4, 240, Fn))                  # [B,240,F+3]
        env = self._ola((self.win2[None, :, :, None] * torch.ones_like(fr[:, :1, None, :])).expand(B, 4, 240, Fn))
        y = (y / env.clamp_min(1e-8))
        y = y.transpose(1, 2).reshape(B, -1)                      # [B,(F+3)*240]
        return y[:, 360:360 + Fn * 240]
    def _tf(self, x):                                              # Transformer (pencereli dikkat), x [B,C,T]
        t = self.d.transformer
        x = x.transpose(1, 2)
        T = x.shape[1]
        pos = torch.arange(T)
        mask = torch.where((pos[:, None] - pos[None, :]).abs() <= t.blocks[0].window, 0.0, -1e9)[None, None]
        for blk in t.blocks:
            b, tt, c = x.shape
            q, k, v = blk.qkv(blk.n1(x)).view(b, tt, 3, blk.heads, c // blk.heads).permute(2, 0, 3, 1, 4)
            q, k = rope_t(q, pos), rope_t(k, pos)
            y = attn(q, k, v, mask)
            x = x + blk.out(y.transpose(1, 2).reshape(b, tt, c))
            g, val = blk.up(blk.n2(x)).chunk(2, dim=-1)
            x = x + blk.down(F.silu(g) * val)
        return t.norm(x).transpose(1, 2)
