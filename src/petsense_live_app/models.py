"""Trainable PetSense components. Input order is text, audio, video."""
import torch
from torch import nn
import torch.nn.functional as F

MODEL_VERSION = 'petsense-stage1-v1'
METHODS = ['text', 'audio', 'video', 'concat', 'cross_attention', 'gated',
           'gated_no_quality', 'gated_no_dropout', 'text_audio', 'text_video', 'audio_video']

class AudioCNN(nn.Module):
    def __init__(self, output=128):
        super().__init__()
        layers, channels = [], 1
        for width in (16,32,64):
            layers.extend([nn.Conv2d(channels,width,3,padding=1,bias=False),
                           nn.BatchNorm2d(width),nn.GELU(),nn.MaxPool2d(2)])
            channels = width
        self.net = nn.Sequential(*layers,nn.AdaptiveAvgPool2d((2,2)),nn.Flatten(),
                                 nn.Linear(256,output),nn.LayerNorm(output),nn.GELU())
    def forward(self, mel): return self.net(mel)

class PetSense(nn.Module):
    def __init__(self, method='gated', dim=128, quality_dim=8, dropout=.2, modality_dropout=.15):
        super().__init__()
        if method not in METHODS: raise ValueError(method)
        self.method = method
        self.modality_dropout = modality_dropout if method in ('gated','gated_no_quality') else 0.
        self.active = {'text':(1,0,0),'audio':(0,1,0),'video':(0,0,1),
            'text_audio':(1,1,0),'text_video':(1,0,1),'audio_video':(0,1,1)}.get(method,(1,1,1))
        def project(size): return nn.Sequential(nn.Linear(size,dim),nn.LayerNorm(dim),nn.GELU(),nn.Dropout(dropout))
        self.text = project(768) if self.active[0] else None
        self.audio = AudioCNN(dim) if self.active[1] else None
        self.video = project(512) if self.active[2] else None
        self.register_buffer('active_mask',torch.tensor(self.active,dtype=torch.bool))
        if method == 'cross_attention':
            self.modality_embedding = nn.Parameter(torch.randn(1,3,dim)*.02)
            self.attention = nn.MultiheadAttention(dim,4,dropout=dropout,batch_first=True)
            self.norm = nn.LayerNorm(dim)
        if method in ('gated','gated_no_quality','gated_no_dropout'):
            qdim = 0 if method=='gated_no_quality' else quality_dim
            self.gate = nn.Sequential(nn.Linear(3*dim+qdim+3,dim),nn.GELU(),nn.Linear(dim,3))
        self.classifier = nn.Sequential(nn.Linear(3*dim,dim),nn.GELU(),nn.Dropout(dropout),nn.Linear(dim,7))
        self.dim = dim

    def forward(self, batch, return_gate=False):
        mask = batch['available'].bool() & self.active_mask[None]
        if self.training and self.modality_dropout:
            keep = mask & (torch.rand(mask.shape,device=mask.device)>=self.modality_dropout)
            empty = ~keep.any(1)
            keep[empty] = mask[empty]  # Never fabricate a missing input.
            mask = keep
        zeros = batch['text'].new_zeros((len(mask),self.dim))
        values = [self.text(batch['text']) if self.text else zeros,
                  self.audio(batch['mel']) if self.audio else zeros,
                  self.video(batch['video']) if self.video else zeros]
        tokens = torch.stack(values,1)*mask[:,:,None]
        gates = None
        if self.method=='cross_attention':
            embedded = (tokens+self.modality_embedding)*mask[:,:,None]
            attention_mask = mask.clone()
            attention_mask[~mask.any(1),0] = True  # Empty rows use a zero placeholder, then are masked out.
            attended,_ = self.attention(embedded,embedded,embedded,key_padding_mask=~attention_mask,need_weights=False)
            tokens = self.norm(tokens+attended)*mask[:,:,None]
        elif hasattr(self,'gate'):
            pieces = [tokens.flatten(1),mask.float()]
            if self.method!='gated_no_quality':
                quality=batch['quality'].clone()
                quality[:,6:8]*=mask[:,0,None]
                quality[:,3:6]*=mask[:,1,None]
                quality[:,0:3]*=mask[:,2,None]
                pieces.append(quality)
            scores = self.gate(torch.cat(pieces,1)).masked_fill(~mask,-1e4)
            gates = scores.softmax(1)*mask
            gates = gates/gates.sum(1,keepdim=True).clamp_min(1e-8)
            tokens = tokens*gates[:,:,None]
        logits = self.classifier(tokens.flatten(1))
        return (logits,gates) if return_gate else logits

def smoke_check(device):
    """Exercise actual forward/backward and missing-modality masking, without downloads."""
    torch.manual_seed(42)
    batch = {'text':torch.randn(4,768,device=device), 'video':torch.randn(4,512,device=device),
        'mel':torch.randn(4,1,64,128,device=device),'quality':torch.randn(4,8,device=device),
        'available':torch.ones(4,3,dtype=torch.bool,device=device)}
    y = torch.tensor([0,1,4,6],device=device)
    for method in METHODS:
        model = PetSense(method).to(device)
        model.train(); logits = model(batch)
        assert logits.shape==(4,7) and torch.isfinite(logits).all()
        loss = F.cross_entropy(logits,y); loss.backward()
        assert all(p.grad is None or torch.isfinite(p.grad).all() for p in model.parameters())
        model.eval()
        if hasattr(model,'gate'):
            missing = dict(batch); missing['available'] = batch['available'].clone()
            missing['available'][:,1] = False
            with torch.no_grad(): output,gate = model(missing,True)
            assert torch.isfinite(output).all() and torch.allclose(gate[:,1],torch.zeros(4,device=device))
            assert torch.allclose(gate.sum(1),torch.ones(4,device=device),atol=1e-6)
        empty = dict(batch); empty['available'] = torch.zeros_like(batch['available'])
        with torch.no_grad(): assert torch.isfinite(model(empty)).all()
        del model
    print('MODEL CHECK PASSED: 11 configurations, finite forward/backward and missing-audio gate masking.')
