"""Allow the stdio worker to unwind local inference on normal termination."""
import signal
import threading


def install_shutdown_handlers():
    """SIGTERM must unwind finally blocks before Swift enforces a hard stop.

    This is installed only by the executable entry point, never on import, so
    embedding and unit tests retain control of their signal handlers.
    """
    if threading.current_thread() is not threading.main_thread():
        return

    def terminate(_signal, _frame):
        raise KeyboardInterrupt("Arrêt du moteur local demandé")

    signal.signal(signal.SIGTERM, terminate)
    if hasattr(signal, "pthread_sigmask"):
        # Some GUI hosts inherit a blocked termination signal into Process.
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
