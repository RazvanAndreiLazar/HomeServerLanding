"""Shared test helpers: load the collector (a file without .py) as a module."""

import importlib.machinery
import importlib.util
import os

SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def load_collector():
    path = os.path.join(SRC, "server-status")
    loader = importlib.machinery.SourceFileLoader("server_status", path)
    spec = importlib.util.spec_from_loader("server_status", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module
