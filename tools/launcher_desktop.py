"""Local Linux/macOS desktop window. All exports use the same release worker."""
import os
from pathlib import Path
import platform
import subprocess
import sys
import uuid

if __package__:
    from . import build
else:
    import build


def latest_package(root, target):
    directory = root / "build/packages" / target
    ready = (p.parent for p in directory.glob("*/BUILD-INFO.txt")
             if not p.parent.name.endswith(".pending"))
    return max(ready, key=lambda p: p.stat().st_mtime_ns, default=None)


def start_worker(root, target, editor, session):
    session.mkdir(parents=True, exist_ok=False)
    command = [sys.executable, "-B", "-u", str(root / "tools/launcher_package.py"),
               "--target", target, "--root", str(root), "--godot", str(editor),
               "--session", str(session)]
    with (session / "worker.log").open("wb") as stream:
        return subprocess.Popen(command, cwd=root, stdin=subprocess.DEVNULL,
                                stdout=stream, stderr=subprocess.STDOUT,
                                env={**os.environ, "PYTHONIOENCODING": "utf-8"})


class DesktopLauncher:
    def __init__(self, window, system, root):
        import tkinter as tk
        from tkinter import ttk

        self.window, self.system, self.root = window, system, root
        self.native = build.select_target(system, None, None)
        self.local = root / "tools/.local"
        self.saved_editor = self.local / ("godot-" + self.native + ".txt")
        self.worker = self.session = None
        self.closing = False
        window.title("NorthernLab · Сборка")
        window.minsize(540, 360)
        window.protocol("WM_DELETE_WINDOW", self.close)
        box = ttk.Frame(window, padding=22)
        box.pack(fill="both", expand=True)
        box.columnconfigure(0, weight=1)
        box.rowconfigure(8, weight=1)
        name, other = ("macOS 15+ · Universal ZIP", "Linux") if system == "Darwin" else ("Linux x86_64 · TAR.GZ", "macOS")
        ttk.Label(box, text="NorthernLab", font=("TkDefaultFont", 20, "bold")).grid(row=0, sticky="w")
        ttk.Label(box, text=name).grid(row=1, sticky="w", pady=(2, 8))
        self.pair = tk.BooleanVar(window, False)
        self.option = ttk.Checkbutton(box, text=f"Также собрать для {other}", variable=self.pair, command=self.refresh)
        self.option.grid(row=2, sticky="w")
        ttk.Label(box, text="Godot 4.7 / 4.7.2 stable · шаблоны той же версии").grid(row=3, sticky="w", pady=(16, 4))
        initial = build.default_editor()
        if self.saved_editor.is_file():
            initial = self.saved_editor.read_text(encoding="utf-8").strip() or initial
        self.editor = tk.StringVar(window, initial)
        self.entry = ttk.Entry(box, textvariable=self.editor, width=48)
        self.entry.grid(row=4, sticky="ew")
        self.choose = ttk.Button(box, text="Выбрать…", command=self.browse)
        self.choose.grid(row=4, column=1, padx=(8, 0), sticky="ew")
        self.action = ttk.Button(box, text="Собрать", command=self.toggle)
        self.action.grid(row=5, sticky="ew", pady=12)
        self.folder = ttk.Button(box, text="Открыть папку", command=self.open_folder)
        self.folder.grid(row=5, column=1, padx=(8, 0), sticky="ew")
        self.progress = ttk.Progressbar(box, mode="indeterminate")
        self.progress.grid(row=6, columnspan=2, sticky="ew")
        self.status = tk.StringVar(window)
        ttk.Label(box, textvariable=self.status, wraplength=500).grid(row=7, columnspan=2, sticky="w", pady=8)
        self.log = tk.Text(box, width=64, height=7, wrap="word", state="disabled", font="TkFixedFont",
                           bg="#101a22", fg="#dce8ef", borderwidth=0, padx=8, pady=8)
        self.log.grid(row=8, columnspan=2, sticky="nsew")
        self.refresh()

    @property
    def target(self):
        return build.package.PAIR if self.pair.get() else self.native

    def refresh(self):
        self.folder.configure(state="normal" if latest_package(self.root, self.target) else "disabled")
        self.status.set("Один импорт для двух архивов." if self.pair.get() else "Будет собрана версия для этой системы.")

    def browse(self):
        from tkinter import filedialog
        path = filedialog.askopenfilename(parent=self.window, title="Выберите Godot.app или исполняемый файл Godot")
        if path:
            self.editor.set(path)

    def open_folder(self):
        folder = latest_package(self.root, self.target)
        if not folder:
            self.refresh()
            return
        try:
            subprocess.Popen(["open" if self.system == "Darwin" else "xdg-open", str(folder)])
        except OSError:
            self.status.set(str(folder))

    def toggle(self):
        if self.worker is not None:
            try:
                (self.session / "cancel.flag").touch()
            except OSError as error:
                self.status.set(str(error))
                return
            self.action.configure(state="disabled")
            self.status.set("Останавливаю сборку…")
            return
        try:
            editor = build.resolve_executable(self.editor.get().strip())
            self.session = self.local / "launcher-logs/sessions" / uuid.uuid4().hex
            self.worker = start_worker(self.root, self.target, editor, self.session)
        except (ValueError, OSError) as error:
            self.status.set(f"Не удалось начать сборку. {error}")
            return
        self.last_size = -1
        self.action.configure(text="Отменить")
        for control in (self.entry, self.choose, self.option):
            control.configure(state="disabled")
        self.status.set("Сборка запущена. Проверяю редактор и шаблоны…")
        self.progress.start()
        self.window.after(150, self.poll)

    def poll(self):
        code = self.worker.poll()
        log = self.session / "worker.log"
        try:
            size = log.stat().st_size
            if size != self.last_size:
                self.last_size = size
                with log.open("rb") as stream:
                    stream.seek(max(0, size - 8192))
                    text = stream.read().decode("utf-8", errors="replace")
                self.log.configure(state="normal")
                self.log.delete("1.0", "end")
                self.log.insert("end", text)
                self.log.see("end")
                self.log.configure(state="disabled")
        except OSError as error:
            self.status.set(str(error))
        if code is None:
            self.window.after(250, self.poll)
            return
        self.worker = None
        self.progress.stop()
        if self.closing:
            self.window.destroy()
            return
        self.action.configure(text="Собрать", state="normal")
        for control in (self.entry, self.choose, self.option):
            control.configure(state="normal")
        self.refresh()
        result = self.root / "build/packages" / self.target / self.session.name
        if code == 0 and (result / "BUILD-INFO.txt").is_file():
            self.status.set("Готово. Нажмите «Открыть папку».")
            try:
                self.saved_editor.write_text(self.editor.get().strip(), encoding="utf-8")
            except OSError:
                self.status.set("Сборка готова. Не удалось запомнить путь к Godot.")
        elif (self.session / "cancel.flag").exists():
            self.status.set("Сборка отменена.")
        else:
            self.status.set(f"Сборка не завершена. Журнал в {log.relative_to(self.root)}")

    def close(self):
        if self.worker is None:
            self.window.destroy()
        else:
            self.closing = True
            self.toggle()


if __name__ == "__main__":
    import tkinter as tk
    window = tk.Tk()
    DesktopLauncher(window, platform.system(), build.ROOT)
    window.mainloop()
