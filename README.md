# Enterprise Kiosk & Dashboard Automation Engine

A high-performance, low-overhead Windows automation engine written in PowerShell 5.1. This utility leverages native Win32 API interoperability (`user32.dll`) via P/Invoke and a standalone Windows Forms interface to orchestrate, rotate, and interact with multi-tab enterprise dashboards (Chrome/Edge) in secure, long-running kiosk environments.

## 🌟 Key Engineering Highlights

* **Native Win32 Interop (P/Invoke):** Bypasses standard slow automation frameworks by binding directly to `user32.dll` for low-level window management, mouse coordinates handling, foreground focus enforcement, and virtual key injections (`keybd_event`, `mouse_event`).
* **Atomic State Persistence:** Implements transactional JSON state management utilizing a randomized temporary staging layer and automated `.bak` rollbacks to eliminate file corruption risks during unplanned power losses.
* **Decoupled Multi-Threading Architecture:** Boots via Single-Threaded Apartment (`STA`) configuration, supporting reactive UI handling (`[System.Windows.Forms.Application]::DoEvents()`) alongside hardware keyboard polling hooks (`GetAsyncKeyState`).
* **Advanced UI Toolkit:** Includes custom search filtering engines for dynamic site lists, cross-monitor virtual boundary safe-guards, context-specific element delays, and an interactive coordinate capture harness.

---

## 🛠️ Tech Stack & Concepts

* **Language:** PowerShell 5.1
* **UI Components:** Windows Forms (`System.Windows.Forms`), System Drawing
* **Core Concepts:** Win32 API Interop, P/Invoke, JSON Deserialization, Transactional IO, STA Runspaces

---

## ⚙️ How It Works (High-Level Architecture)

1. **Environment Bootstrap:** The script checks execution states, re-routing itself safely into an `STA` runspace if initialized incorrectly.
2. **State Verification:** Looks for historical operational states under `%APPDATA%\ChromeTabCycle\state.json`. If corrupted, the fallback transactional chain automatically initializes standard values.
3. **Target Hooking:** Dynamically queries Windows processes to pinpoint target browser thread orchestration points via OS Window Classes (`Chrome_WidgetWin_1`).
4. **Execution Loop:** Orchestrates dashboard tab cycles, executing atomic UI element interactions (clicks, key combinations) mapped against user-defined, coordinate-safe virtual screens.

---

## 🚀 Getting Started

### Prerequisites
* Windows 10 / 11 / Windows Server
* PowerShell 5.1+
* Google Chrome or Microsoft Edge

### Installation & Execution
1. Clone the repository:
```bash
   git clone [https://github.com/NaorBeeri1/Enterprise-Kiosk-Automation.git](https://github.com/NaorBeeri1/Enterprise-Kiosk-Automation.git)
   cd Enterprise-Kiosk-Automation
