# Third-Party Notices

Link Core contains software derived from
[`danielpaulus/go-ios`](https://github.com/danielpaulus/go-ios), pinned by
RoamPair to an exact upstream commit and modified by the repository-owned
downstream patch.

The optional userspace TCP forwarding experiment under
`experiments/gvisor-netstack/` uses
[`gVisor`](https://github.com/google/gvisor) under the Apache License 2.0 and
[`golang.org/x/mobile`](https://go.googlesource.com/mobile) under the Go BSD
license. This experiment is not linked into the normal iOS build. RoamPair
does not include Tailscale code.

## MIT License

Copyright (c) 2019 danielpaulus

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
