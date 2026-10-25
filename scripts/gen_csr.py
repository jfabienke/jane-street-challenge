#!/usr/bin/env python3
# Wrapper delegating to gen_isa_csr.py (REQ-FR-COMP-07)
import sys
from gen_isa_csr import main
if __name__ == '__main__':
    sys.exit(main())
