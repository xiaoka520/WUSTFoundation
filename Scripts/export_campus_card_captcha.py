"""Export user-provided four-character checkpoint. No training or login requests.
Usage: Python with torch/coremltools/Pillow/numpy installed, script EXTRACTED_ROOT OUTPUT.mlpackage
"""
import hashlib, json, sys
from pathlib import Path
import numpy as np
import torch
from torch import nn
import coremltools as ct

root, destination = map(Path, sys.argv[1:])
run = root / 'four_contrast_run'
checkpoint = run / 'final.pt'
sha = hashlib.sha256(checkpoint.read_bytes()).hexdigest()
assert sha == json.loads((run / 'verified.json').read_text())['checkpoint_sha256']
state = torch.load(checkpoint, map_location='cpu', weights_only=True)
cfg = state['cfg']
assert cfg == json.loads((run / 'config.json').read_text())['cfg']
assert cfg['alphabet'] == '23456789abcdefghijklmnpqrstuvwxyz' and cfg['contrast'] and state['epoch'] == 24
class Swap(nn.Module):
    def forward(self, x): return x.transpose(1, 2)
layers, previous = [], 3
for channel in cfg['channels']:
    for _ in range(2):
        layers.extend([nn.Conv2d(previous, channel, 3, padding=1, bias=False), nn.BatchNorm2d(channel), nn.ReLU()])
        previous = channel
    layers.append(nn.MaxPool2d(2))
layers.extend([nn.Conv2d(previous, 128, (5,5), stride=(1,4), padding=(0,1), bias=False),
    nn.BatchNorm2d(128), nn.ReLU(), nn.Dropout(cfg['dropout']), nn.Conv2d(128, len(cfg['alphabet']), 1), nn.Flatten(2), Swap()])
net = nn.Sequential(*layers).eval()
net.load_state_dict(state['model'])
torch.set_num_threads(4)
traced = torch.jit.trace(net, torch.zeros(1,3,40,120))
model = ct.convert(traced, convert_to='mlprogram', minimum_deployment_target=ct.target.iOS15,
    inputs=[ct.TensorType(name='pixels', shape=(1,3,40,120), dtype=np.float32)],
    outputs=[ct.TensorType(name='logits', dtype=np.float32)], compute_precision=ct.precision.FLOAT32)
model.short_description = 'Campus card four-character CAPTCHA. Requires external per-image RGB-frequency contrast preprocessing.'
model.user_defined_metadata['alphabet'] = cfg['alphabet']
model.user_defined_metadata['preprocessing'] = cfg['preprocessing']
model.user_defined_metadata['checkpoint_sha256'] = sha
if destination.exists(): raise FileExistsError(destination)
destination.parent.mkdir(parents=True, exist_ok=True)
model.save(str(destination))
print('Exported', destination, sha)
