# /// script
# requires-python = ">=3.12"
# dependencies = ["PyOpenGL==3.1.10", "numpy==2.5.5", "pillow==13.0.0", "texture2ddecoder==1.0.6"]
# ///
"""Decode a DDS the tool wrote with decoders that are not the tool's own.

    uv run tools/decode-outside.py FILE.dds UNPACKED.png [--level N] [--no-gpu]

FILE.dds is a container `bc7enc` wrote and UNPACKED.png is what the same run's
`--unpack` wrote, which is the tool's own decode of level 0 — or of level N,
with `--unpack-level N` there and `--level N` here. The script decodes that
level's blocks twice more and prints the largest difference from the tool's
decode, per channel the format carries:

    software  texture2ddecoder, an unrelated C++ decoder, given the blocks
    pillow    Pillow, given the DDS file itself (top level only), so its own
              header parser has to accept the container
    gpu       the graphics card: the blocks are uploaded as a compressed
              texture and each texel is fetched by a fragment shader into an
              RGBA8 target, so the card's texture unit does the decoding

A mistake shared by the tool's encoder and its decoder shows up here as a
difference, because neither of these knows about either. The exit status is 1
when a difference exceeds the format's allowance: 0 for BC7, whose decode the
format defines exactly, and for BC1-BC5 the allowance given with --allow
(default 0 for software and 2 for the GPU). BC1-BC5 leave the interpolation's
precision to the decoder: the tool's decode is upstream's, which truncates,
and a card rounds an approximation of its own — on a Radeon RX 7900 XTX a BC4
value of 191.857 reads 193 where the tool reads 191. A wrong block is tens of
levels away, not two.
The GPU decode needs a headless OpenGL context (EGL). The script reports a
skip on --no-gpu or if the context is unavailable. Errors after setup fail
the check.
"""

from __future__ import annotations

import argparse
import ctypes
import os
import struct
import sys

import numpy as np

# dxgi format -> (name, block bytes, channels compared, GL internal format)
FORMATS = {
    98: ("bc7", 16, 4, 0x8E8C),
    99: ("bc7", 16, 4, 0x8E8C),
    71: ("bc1", 8, 4, 0x83F1),
    72: ("bc1", 8, 4, 0x83F1),
    77: ("bc3", 16, 4, 0x83F3),
    78: ("bc3", 16, 4, 0x83F3),
    80: ("bc4", 8, 1, 0x8DBB),
    83: ("bc5", 16, 2, 0x8DBD),
}


def read_dds(path: str, level: int = 0):
    try:
        with open(path, "rb") as stream:
            data = stream.read()
    except OSError as error:
        sys.exit(f"decode-outside: cannot read {path}: {error}")
    if data[:4] != b"DDS " or data[84:88] != b"DX10":
        sys.exit(f"decode-outside: {path} is not a DX10 DDS")
    header_size = 148
    if len(data) < header_size:
        sys.exit(f"decode-outside: {path} has a truncated DX10 DDS header ({len(data)} of {header_size} bytes)")
    height, width = struct.unpack_from("<2I", data, 12)
    if width == 0 or height == 0:
        sys.exit(f"decode-outside: {path} has invalid dimensions {width}x{height}")
    levels = max(1, struct.unpack_from("<I", data, 28)[0])
    if levels > max(width, height).bit_length():
        sys.exit(f"decode-outside: {path} declares {levels} mip levels for {width}x{height}")
    dxgi = struct.unpack_from("<I", data, 128)[0]
    if dxgi not in FORMATS:
        sys.exit(f"decode-outside: {path} has DXGI format {dxgi}, which this script does not decode")
    if level < 0 or level >= levels:
        sys.exit(f"decode-outside: {path} has {levels} level(s), not a level {level}")
    name, block_bytes, channels, gl_format = FORMATS[dxgi]
    # A DDS stores its levels largest first, each halved and never below one.
    offset = header_size
    for _ in range(level):
        offset += ((width + 3) // 4) * ((height + 3) // 4) * block_bytes
        width, height = max(1, width // 2), max(1, height // 2)
    size = ((width + 3) // 4) * ((height + 3) // 4) * block_bytes
    # texture2ddecoder computes the RGBA allocation with 32-bit arithmetic
    # and passes only the source pointer to its native decoder.
    if width * height * 4 > 0x7fffffff:
        sys.exit(f"decode-outside: {path} level {level} is too large for the decoder")
    if len(data) < offset + size:
        available = max(0, len(data) - offset)
        sys.exit(f"decode-outside: {path} has a truncated level {level} ({available} of {size} bytes)")
    return name, width, height, channels, gl_format, data[offset : offset + size]


def software(name: str, blocks: bytes, width: int, height: int) -> np.ndarray:
    import texture2ddecoder

    bgra = getattr(texture2ddecoder, f"decode_{name}")(blocks, width, height)
    return np.frombuffer(bgra, np.uint8).reshape(height, width, 4)[..., [2, 1, 0, 3]]


def gl_text(value) -> str:
    """OpenGL info strings are specified as UTF-8. A driver that emits a
    latin-1 trademark or a log that is not valid UTF-8 must not abort the
    decode: the bytes are shown with U+FFFD in place of the bad sequence.
    """
    if isinstance(value, str):
        return value
    return bytes(value).decode("utf-8", "replace")


class _GpuUnavailable(Exception):
    pass


def gpu(gl_format: int, blocks: bytes, width: int, height: int):
    os.environ.setdefault("PYOPENGL_PLATFORM", "egl")
    try:
        from OpenGL import EGL, GL

        display = EGL.eglGetDisplay(EGL.EGL_DEFAULT_DISPLAY)
        if not EGL.eglInitialize(display, ctypes.c_long(), ctypes.c_long()):
            raise RuntimeError("EGL did not initialise")
        EGL.eglBindAPI(EGL.EGL_OPENGL_API)
        attributes = (ctypes.c_int * 5)(EGL.EGL_SURFACE_TYPE, EGL.EGL_PBUFFER_BIT, EGL.EGL_RENDERABLE_TYPE, EGL.EGL_OPENGL_BIT, EGL.EGL_NONE)
        configs = (EGL.EGLConfig * 1)()
        count = ctypes.c_long()
        if not EGL.eglChooseConfig(display, attributes, configs, 1, count) or count.value < 1:
            raise RuntimeError("EGL offers no OpenGL config")
        context = EGL.eglCreateContext(display, configs[0], EGL.EGL_NO_CONTEXT, None)
        if not EGL.eglMakeCurrent(display, EGL.EGL_NO_SURFACE, EGL.EGL_NO_SURFACE, context):
            raise RuntimeError("EGL could not make a surfaceless context current")
    except Exception as error:
        raise _GpuUnavailable(str(error)) from error

    renderer = gl_text(GL.glGetString(GL.GL_RENDERER))

    source = GL.glGenTextures(1)
    GL.glBindTexture(GL.GL_TEXTURE_2D, source)
    GL.glPixelStorei(GL.GL_UNPACK_ALIGNMENT, 1)
    GL.glCompressedTexImage2D(GL.GL_TEXTURE_2D, 0, gl_format, width, height, 0, blocks)
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MIN_FILTER, GL.GL_NEAREST)
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MAG_FILTER, GL.GL_NEAREST)
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MAX_LEVEL, 0)

    target = GL.glGenTextures(1)
    GL.glBindTexture(GL.GL_TEXTURE_2D, target)
    GL.glTexImage2D(GL.GL_TEXTURE_2D, 0, GL.GL_RGBA8, width, height, 0, GL.GL_RGBA, GL.GL_UNSIGNED_BYTE, None)
    framebuffer = GL.glGenFramebuffers(1)
    GL.glBindFramebuffer(GL.GL_FRAMEBUFFER, framebuffer)
    GL.glFramebufferTexture2D(GL.GL_FRAMEBUFFER, GL.GL_COLOR_ATTACHMENT0, GL.GL_TEXTURE_2D, target, 0)
    if GL.glCheckFramebufferStatus(GL.GL_FRAMEBUFFER) != GL.GL_FRAMEBUFFER_COMPLETE:
        raise RuntimeError("the render target is incomplete")

    def shader(kind, text):
        handle = GL.glCreateShader(kind)
        GL.glShaderSource(handle, text)
        GL.glCompileShader(handle)
        if not GL.glGetShaderiv(handle, GL.GL_COMPILE_STATUS):
            raise RuntimeError(gl_text(GL.glGetShaderInfoLog(handle)))
        return handle

    program = GL.glCreateProgram()
    GL.glAttachShader(program, shader(GL.GL_VERTEX_SHADER, """#version 330
        void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 4.0 - 1.0, 0.0, 1.0); }"""))
    GL.glAttachShader(program, shader(GL.GL_FRAGMENT_SHADER, """#version 330
        uniform sampler2D blocks; out vec4 texel;
        void main() { texel = texelFetch(blocks, ivec2(gl_FragCoord.xy), 0); }"""))
    GL.glLinkProgram(program)
    if not GL.glGetProgramiv(program, GL.GL_LINK_STATUS):
        raise RuntimeError(gl_text(GL.glGetProgramInfoLog(program)))
    GL.glUseProgram(program)
    GL.glActiveTexture(GL.GL_TEXTURE0)
    GL.glBindTexture(GL.GL_TEXTURE_2D, source)
    GL.glBindVertexArray(GL.glGenVertexArrays(1))
    GL.glViewport(0, 0, width, height)
    GL.glDisable(GL.GL_FRAMEBUFFER_SRGB)
    GL.glDrawArrays(GL.GL_TRIANGLES, 0, 3)
    GL.glPixelStorei(GL.GL_PACK_ALIGNMENT, 1)
    pixels = GL.glReadPixels(0, 0, width, height, GL.GL_RGBA, GL.GL_UNSIGNED_BYTE)
    if GL.glGetError() != GL.GL_NO_ERROR:
        raise RuntimeError("OpenGL reported an error")
    return np.frombuffer(pixels, np.uint8).reshape(height, width, 4), renderer


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("dds")
    parser.add_argument("unpacked")
    parser.add_argument("--no-gpu", action="store_true")
    parser.add_argument("--level", type=int, default=0, help="the mip level to decode; UNPACKED is then what --unpack-level wrote")
    parser.add_argument("--allow", type=int, default=None, help="largest BC1-BC5 difference accepted from either decoder")
    args = parser.parse_args()

    from PIL import Image

    name, width, height, channels, gl_format, blocks = read_dds(args.dds, args.level)
    own = np.asarray(Image.open(args.unpacked).convert("RGBA"))
    if own.shape[:2] != (height, width):
        sys.exit(f"decode-outside: {args.unpacked} is {own.shape[1]}x{own.shape[0]}, the container is {width}x{height}")

    def worst(other: np.ndarray) -> int:
        return int(np.abs(own[..., :channels].astype(np.int16) - other[..., :channels]).max())

    failed = False
    difference = worst(software(name, blocks, width, height))
    limit = 0 if name == "bc7" or args.allow is None else args.allow
    failed |= difference > limit
    line = f"{name} {width}x{height} software max={difference}"

    # Pillow reads the container itself, with its own header parser and its
    # own decoders, so it also says whether another reader accepts the file.
    # It reads the top level only.
    if args.level == 0:
        try:
            with Image.open(args.dds) as container:
                reread = np.asarray(container.convert("RGBA"))
        except Exception as error:
            failed = True
            line += f" pillow=rejected ({error})"
        else:
            if reread.shape != own.shape:
                failed = True
                line += f" pillow=wrong-size {reread.shape[1]}x{reread.shape[0]}"
            else:
                difference = worst(reread)
                failed |= difference > (0 if name == "bc7" or args.allow is None else args.allow)
                line += f" pillow max={difference}"

    if args.no_gpu:
        line += " gpu=skipped"
    else:
        try:
            decoded, renderer = gpu(gl_format, blocks, width, height)
        except _GpuUnavailable as error:
            line += f" gpu=unavailable ({error})"
        except Exception as error:
            failed = True
            line += " gpu=failed"
            print(f"decode-outside: GPU check failed ({error})", file=sys.stderr)
        else:
            difference = worst(decoded)
            limit = 0 if name == "bc7" else (2 if args.allow is None else args.allow)
            failed |= difference > limit
            line += f" gpu max={difference} ({renderer})"
    print(line)
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
