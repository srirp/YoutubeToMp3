#import "PythonBridge.h"
#import <Python/Python.h>

typedef void (^ProgressBlock)(double, NSString *);
static ProgressBlock gProgress;

// Python-callable: _native_progress(fraction, message)
static PyObject *native_progress(PyObject *self, PyObject *args) {
    double f; const char *msg = "";
    if (!PyArg_ParseTuple(args, "d|s", &f, &msg)) return NULL;
    ProgressBlock cb = gProgress;
    if (cb) cb(f, [NSString stringWithUTF8String:msg]);
    Py_RETURN_NONE;
}
static PyMethodDef progress_def = {"_native_progress", native_progress, METH_VARARGS, NULL};

static NSString *lastPythonError(void) {
    if (!PyErr_Occurred()) return @"Unknown Python error";
    PyObject *t, *v, *tb;
    PyErr_Fetch(&t, &v, &tb);
    PyErr_NormalizeException(&t, &v, &tb);
    NSString *out = @"Python error";
    if (v) {
        PyObject *s = PyObject_Str(v);
        const char *c = s ? PyUnicode_AsUTF8(s) : NULL;
        if (c) out = [NSString stringWithUTF8String:c];
        Py_XDECREF(s);
    }
    Py_XDECREF(t); Py_XDECREF(v); Py_XDECREF(tb);
    PyErr_Clear();
    return out;
}

static BOOL gStarted = NO;
static NSString *startPython(void) {
    if (gStarted) return nil;
    NSString *res = [[NSBundle mainBundle] resourcePath];
    NSString *home = [res stringByAppendingPathComponent:@"python"];
    NSString *appDir = [res stringByAppendingPathComponent:@"app"];

    setenv("PYTHON_COLORS", "0", 1);
    PyStatus status;
    PyPreConfig pre; PyConfig config;
    PyPreConfig_InitPythonConfig(&pre);
    pre.utf8_mode = 1;
    status = Py_PreInitialize(&pre);
    if (PyStatus_Exception(status)) return [NSString stringWithFormat:@"Python preinit failed: %s", status.err_msg];

    PyConfig_InitPythonConfig(&config);
    config.write_bytecode = 0;
    wchar_t *w = Py_DecodeLocale(home.UTF8String, NULL);
    status = PyConfig_SetString(&config, &config.home, w);
    PyMem_RawFree(w);
    if (PyStatus_Exception(status)) { PyConfig_Clear(&config); return @"Python config (home) failed"; }
    status = PyConfig_Read(&config);
    if (PyStatus_Exception(status)) { PyConfig_Clear(&config); return [NSString stringWithFormat:@"Python config failed: %s", status.err_msg]; }
    w = Py_DecodeLocale(appDir.UTF8String, NULL);
    PyWideStringList_Insert(&config.module_search_paths, 0, w);
    PyMem_RawFree(w);
    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return [NSString stringWithFormat:@"Python init failed: %s", status.err_msg];

    // Belt and braces: make sure the app dir is importable.
    {
        PyObject *sys = PyImport_ImportModule("sys");
        PyObject *path = sys ? PyObject_GetAttrString(sys, "path") : NULL;
        PyObject *d = PyUnicode_FromString(appDir.UTF8String);
        if (path && d && PySequence_Contains(path, d) != 1) PyList_Insert(path, 0, d);
        Py_XDECREF(d); Py_XDECREF(path); Py_XDECREF(sys);
        PyErr_Clear();
    }

    // Release the GIL so any thread may take it with PyGILState_Ensure.
    PyEval_SaveThread();
    gStarted = YES;
    return nil;
}

@implementation PythonBridge

+ (NSString *)downloadURL:(NSString *)url outputDir:(NSString *)dir
                 progress:(void (^)(double, NSString *))progress
                    error:(NSString **)error {
    static dispatch_once_t once; static NSString *startErr;
    dispatch_once(&once, ^{ startErr = startPython(); });
    if (startErr) { if (error) *error = startErr; return nil; }

    gProgress = progress;
    NSString *result = nil, *err = nil;
    PyGILState_STATE gil = PyGILState_Ensure();

    PyObject *mod = PyImport_ImportModule("ytbridge");
    if (!mod) {
        NSString *appDir = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"app"];
        NSArray *listing = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:appDir error:nil];
        err = [NSString stringWithFormat:@"Import failed: %@ (app dir contents: %@)", lastPythonError(), listing ?: @"missing"];
    } else {
        PyObject *fn = PyObject_GetAttrString(mod, "download");
        PyObject *cb = PyCFunction_New(&progress_def, NULL);
        PyObject *ret = fn ? PyObject_CallFunction(fn, "ssO", url.UTF8String, dir.UTF8String, cb) : NULL;
        if (ret && PyUnicode_Check(ret)) {
            result = [NSString stringWithUTF8String:PyUnicode_AsUTF8(ret)];
        } else {
            err = lastPythonError();
        }
        Py_XDECREF(ret); Py_XDECREF(cb); Py_XDECREF(fn); Py_DECREF(mod);
    }
    PyGILState_Release(gil);
    gProgress = nil;
    if (!result && error) *error = err ?: @"Download failed";
    return result;
}

+ (NSString *)downloadPlaylistURL:(NSString *)url outputDir:(NSString *)dir
                         progress:(void (^)(double, NSString *))progress
                            error:(NSString **)error {
    static dispatch_once_t once; static NSString *startErr;
    dispatch_once(&once, ^{ startErr = startPython(); });
    if (startErr) { if (error) *error = startErr; return nil; }

    gProgress = progress;
    NSString *result = nil, *err = nil;
    PyGILState_STATE gil = PyGILState_Ensure();
    PyObject *mod = PyImport_ImportModule("ytbridge");
    if (!mod) {
        err = [NSString stringWithFormat:@"Import failed: %@", lastPythonError()];
    } else {
        PyObject *fn = PyObject_GetAttrString(mod, "download_playlist");
        PyObject *cb = PyCFunction_New(&progress_def, NULL);
        PyObject *ret = fn ? PyObject_CallFunction(fn, "ssO", url.UTF8String, dir.UTF8String, cb) : NULL;
        if (ret && PyUnicode_Check(ret)) result = [NSString stringWithUTF8String:PyUnicode_AsUTF8(ret)];
        else err = lastPythonError();
        Py_XDECREF(ret); Py_XDECREF(cb); Py_XDECREF(fn); Py_DECREF(mod);
    }
    PyGILState_Release(gil);
    gProgress = nil;
    if (!result && error) *error = err ?: @"Playlist download failed";
    return result;
}

+ (NSString *)searchQuery:(NSString *)query error:(NSString **)error {
    static dispatch_once_t once; static NSString *startErr;
    dispatch_once(&once, ^{ startErr = startPython(); });
    if (startErr) { if (error) *error = startErr; return nil; }

    NSString *result = nil, *err = nil;
    PyGILState_STATE gil = PyGILState_Ensure();
    PyObject *mod = PyImport_ImportModule("ytbridge");
    if (!mod) {
        err = [NSString stringWithFormat:@"Import failed: %@", lastPythonError()];
    } else {
        PyObject *fn = PyObject_GetAttrString(mod, "search");
        PyObject *ret = fn ? PyObject_CallFunction(fn, "s", query.UTF8String) : NULL;
        if (ret && PyUnicode_Check(ret)) result = [NSString stringWithUTF8String:PyUnicode_AsUTF8(ret)];
        else err = lastPythonError();
        Py_XDECREF(ret); Py_XDECREF(fn); Py_DECREF(mod);
    }
    PyGILState_Release(gil);
    if (!result && error) *error = err ?: @"Search failed";
    return result;
}

@end
