"""Keep the two shipped Kokoro voices and remove unused embeddings from the app."""
from pathlib import Path
import sys

import numpy as np

source, target = map(Path, sys.argv[1:])
with np.load(source, allow_pickle=False) as bank:
    voices = {name: bank[name] for name in ('af_heart', 'bf_emma')}
    np.savez_compressed(target, **voices)
