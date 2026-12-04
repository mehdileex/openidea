"""Exercise the bundled Mesa and libsoup TLS stack with runtime loader paths."""
import ctypes as c
import http.server
import os
import ssl
import sys
import threading


def bind(library, name, result, *args):
    function = getattr(library, name)
    function.restype = result
    function.argtypes = args
    return function


def check_egl():
    os.environ["EGL_PLATFORM"] = "surfaceless"
    egl = c.CDLL("libEGL.so.1")
    gles = c.CDLL("libGLESv2.so.2")
    ptr = c.c_void_p
    ints = c.POINTER(c.c_int)
    display = bind(egl, "eglGetDisplay", ptr, ptr)(None)
    major, minor = c.c_int(), c.c_int()
    if not bind(egl, "eglInitialize", c.c_uint, ptr, ints, ints)(display, c.byref(major), c.byref(minor)):
        raise SystemExit("Bundled Mesa could not initialize an EGL display")

    egl_none, egl_open_gles, egl_pbuffer, egl_es2 = 0x3038, 0x30A0, 1, 4
    config_attrs = (c.c_int * 5)(0x3033, egl_pbuffer, 0x3040, egl_es2, egl_none)
    config, count = ptr(), c.c_int()
    choose = bind(egl, "eglChooseConfig", c.c_uint, ptr, ints, c.POINTER(ptr), c.c_int, ints)
    if not choose(display, config_attrs, c.byref(config), 1, c.byref(count)) or count.value != 1:
        raise SystemExit("Bundled Mesa could not choose a software EGL configuration")
    bind(egl, "eglBindAPI", c.c_uint, c.c_uint)(egl_open_gles)
    attrs = (c.c_int * 3)(0x3098, 2, egl_none)
    context = bind(egl, "eglCreateContext", ptr, ptr, ptr, ptr, ints)(display, config, None, attrs)
    if not context or not bind(egl, "eglMakeCurrent", c.c_uint, ptr, ptr, ptr, ptr)(display, None, None, context):
        raise SystemExit("Bundled Mesa could not create a software EGL context")
    renderer = bind(gles, "glGetString", c.c_char_p, c.c_uint)(0x1F01)
    if renderer is None or b"llvmpipe" not in renderer.lower():
        raise SystemExit(f"Expected llvmpipe, got {renderer!r}")
    print(f"EGL renderer: {renderer.decode()}")


def check_tls(certificate, private_key):
    gio = c.CDLL("libgio-2.0.so.0")
    soup = c.CDLL("libsoup-3.0.so.0")
    ptr = c.c_void_p
    backend = bind(gio, "g_tls_backend_get_default", ptr)()
    if not bind(gio, "g_tls_backend_supports_tls", c.c_int, ptr)(backend):
        raise SystemExit("Bundled GIO could not load its TLS provider")

    class GError(c.Structure):
        _fields_ = [("domain", c.c_uint32), ("code", c.c_int), ("message", c.c_char_p)]

    body = b"Rocky AppImage TLS check"

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, private_key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            session = bind(soup, "soup_session_new", ptr)()
            bind(soup, "soup_session_set_timeout", None, ptr, c.c_uint)(session, 10)
            url = f"https://127.0.0.1:{server.server_port}/".encode()
            new_message = bind(soup, "soup_message_new", ptr, c.c_char_p, c.c_char_p)
            send = bind(soup, "soup_session_send_and_read", ptr, ptr, ptr, ptr, c.POINTER(c.POINTER(GError)))
            error = c.POINTER(GError)()
            if send(session, new_message(b"GET", url), None, c.byref(error)):
                raise SystemExit("Bundled libsoup accepted a certificate without trust")
            if not error:
                raise SystemExit("Bundled libsoup returned no TLS error for the untrusted certificate")
            tls_quark = bind(gio, "g_tls_error_quark", c.c_uint)()
            if error.contents.domain != tls_quark or error.contents.code != 2:
                raise SystemExit(f"Unexpected TLS error: {error.contents.message.decode()}")

            error = c.POINTER(GError)()
            create_db = bind(gio, "g_tls_file_database_new", ptr, c.c_char_p, c.POINTER(c.POINTER(GError)))
            database = create_db(os.fsencode(certificate), c.byref(error))
            if not database:
                raise SystemExit("Cannot load the test CA into the bundled TLS backend")
            bind(soup, "soup_session_set_tls_database", None, ptr, ptr)(session, database)
            message = new_message(b"GET", url)
            payload = send(session, message, None, c.byref(error))
            if not payload:
                detail = error.contents.message.decode() if error else "unknown error"
                raise SystemExit(f"Bundled libsoup rejected the trusted test certificate: {detail}")
            status = bind(soup, "soup_message_get_status", c.c_uint, ptr)(message)
            glib = c.CDLL("libglib-2.0.so.0")
            size = c.c_size_t()
            data = bind(glib, "g_bytes_get_data", ptr, ptr, c.POINTER(c.c_size_t))(payload, c.byref(size))
            if status != 200 or c.string_at(data, size.value) != body:
                raise SystemExit("Bundled libsoup did not read the expected HTTPS response")
            print("Bundled libsoup rejected an untrusted certificate and read a trusted HTTPS response.")
        finally:
            server.shutdown()
            thread.join()


check_egl()
check_tls(*sys.argv[1:])
