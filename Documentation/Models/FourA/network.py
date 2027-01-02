from torch import nn


def network(cfg):
    layers = []
    incoming = 3
    for channels in cfg["channels"]:
        for _ in range(2):
            layers.extend([nn.Conv2d(incoming, channels, 3, padding=1, bias=False),
                           nn.BatchNorm2d(channels), nn.ReLU()])
            incoming = channels
        layers.append(nn.MaxPool2d(2))
    # 6 x 16 features. Five overlapping windows share a classifier.
    layers.extend([nn.Conv2d(incoming, 128, (6, 4), stride=(1, 3), bias=False),
                   nn.BatchNorm2d(128), nn.ReLU(), nn.Dropout(cfg["dropout"]),
                   nn.Conv2d(128, len(cfg["alphabet"]), 1), nn.Flatten(2), Swap()])
    return nn.Sequential(*layers)


class Swap(nn.Module):
    def forward(self, x):
        return x.transpose(1, 2)


def network(cfg):
    layers=[]
    prev=3
    for c in cfg['channels']:
        for _ in range(2):
            layers.extend([nn.Conv2d(prev,c,3,padding=1,bias=False),nn.BatchNorm2d(c),nn.ReLU()])
            prev=c
        layers.append(nn.MaxPool2d(2))
    layers.extend([nn.Conv2d(prev,128,(5,5),stride=(1,4),padding=(0,1),bias=False),
        nn.BatchNorm2d(128),nn.ReLU(),nn.Dropout(cfg['dropout']),
        nn.Conv2d(128,len(cfg['alphabet']),1),nn.Flatten(2),Swap()])
    return nn.Sequential(*layers)
