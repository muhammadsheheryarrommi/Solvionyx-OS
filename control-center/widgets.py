"""Building blocks for the Control Center's Aurora layout.

Qt Style Sheets do most of the appearance; these classes exist for the parts
QSS cannot express -- a painted hero image, a coloured icon chip, a card that
knows how to lay itself out -- and to stop the same twenty lines of layout
code being written eight times.

NO STYLESHEET STRINGS ARE BUILT HERE. Colour and state come from Qt
properties that ui/style.qss selects on ([state="good"]), so appearance stays
in the stylesheet where it can be seen all at once, rather than being
assembled from f-strings scattered through the logic.
"""

from __future__ import annotations

import os

from PyQt5 import QtCore, QtGui, QtWidgets


def _label(text, obj=None, wrap=False):
    lbl = QtWidgets.QLabel(text)
    if obj:
        lbl.setObjectName(obj)
    lbl.setWordWrap(wrap)
    return lbl


class Card(QtWidgets.QFrame):
    """A white rounded panel. Everything on the overview sits in one."""

    def __init__(self, obj="card", spacing=10, margins=(16, 14, 16, 14)):
        super().__init__()
        self.setObjectName(obj)
        self.body = QtWidgets.QVBoxLayout(self)
        self.body.setContentsMargins(*margins)
        self.body.setSpacing(spacing)

    def add(self, widget):
        self.body.addWidget(widget)
        return widget

    def add_layout(self, layout):
        self.body.addLayout(layout)
        return layout


class IconChip(QtWidgets.QLabel):
    """The rounded coloured square behind a status card's glyph.

    Painted rather than styled: QSS can round a QLabel, but a gradient fill
    plus a centred glyph in one widget is less code here than three nested
    widgets and a stylesheet rule.
    """

    def __init__(self, glyph: str, colour: str, size: int = 46):
        super().__init__()
        self.setObjectName("iconChip")
        self._glyph = glyph
        self._colour = QtGui.QColor(colour)
        self.setFixedSize(size, size)

    def paintEvent(self, _event):
        painter = QtGui.QPainter(self)
        painter.setRenderHint(QtGui.QPainter.Antialiasing)
        rect = QtCore.QRectF(self.rect())
        painter.setBrush(self._colour)
        painter.setPen(QtCore.Qt.NoPen)
        painter.drawRoundedRect(rect, 13, 13)
        painter.setPen(QtGui.QColor("#ffffff"))
        font = painter.font()
        font.setPointSize(int(self.height() * 0.42))
        painter.setFont(font)
        painter.drawText(rect, QtCore.Qt.AlignCenter, self._glyph)


class StatusCard(Card):
    """One of the four cards across the top: title, state, and a few lines."""

    def __init__(self, title: str, glyph: str, colour: str):
        super().__init__()
        head = QtWidgets.QHBoxLayout()
        head.setSpacing(12)
        head.addWidget(IconChip(glyph, colour), 0, QtCore.Qt.AlignTop)

        words = QtWidgets.QVBoxLayout()
        words.setSpacing(2)
        words.addWidget(_label(title, "cardTitle"))

        state_row = QtWidgets.QHBoxLayout()
        state_row.setSpacing(6)
        self.dot = _label("●")
        self.dot.setObjectName("statusText")
        self.state = _label("Checking…", "statusText")
        state_row.addWidget(self.dot)
        state_row.addWidget(self.state)
        state_row.addStretch(1)
        words.addLayout(state_row)

        head.addLayout(words, 1)
        self.add_layout(head)

        self.lines = QtWidgets.QVBoxLayout()
        self.lines.setSpacing(3)
        self.add_layout(self.lines)
        self.body.addStretch(1)

    def set_state(self, text: str, state: str = "good"):
        """state is one of good | warn | bad -- a Qt property the stylesheet
        selects on, so no colour is decided here."""
        self.state.setText(text)
        for widget in (self.state, self.dot):
            widget.setProperty("state", state)
            # Qt does not restyle on a property change by itself.
            widget.style().unpolish(widget)
            widget.style().polish(widget)

    def set_lines(self, entries):
        """entries: [(text, kind)] where kind is 'tick', 'cross' or None."""
        while self.lines.count():
            item = self.lines.takeAt(0)
            if item.widget():
                item.widget().deleteLater()
        for text, kind in entries:
            if kind in ("tick", "cross"):
                row = QtWidgets.QHBoxLayout()
                row.setSpacing(7)
                row.addWidget(_label("✓" if kind == "tick" else "✕",
                                     "tick" if kind == "tick" else "cross"))
                row.addWidget(_label(text, "cardValue"), 1)
                self.lines.addLayout(row)
            else:
                self.lines.addWidget(_label(text, "muted" if kind == "muted" else "cardValue"))


class RailRow(QtWidgets.QPushButton):
    """One row in the right-hand rail: glyph, title, value, chevron."""

    def __init__(self, glyph: str, title: str, value: str, on_click=None):
        super().__init__()
        self.setObjectName("rowBtn")
        self.setCursor(QtCore.Qt.PointingHandCursor if on_click else QtCore.Qt.ArrowCursor)

        row = QtWidgets.QHBoxLayout(self)
        row.setContentsMargins(12, 10, 12, 10)
        row.setSpacing(10)
        row.addWidget(_label(glyph, "cardTitle"))

        words = QtWidgets.QVBoxLayout()
        words.setSpacing(1)
        words.addWidget(_label(title, "cardTitle"))
        self.value = _label(value, "muted")
        words.addWidget(self.value)
        row.addLayout(words, 1)

        if on_click:
            row.addWidget(_label("›", "muted"))
            self.clicked.connect(on_click)

    def set_value(self, text: str):
        self.value.setText(text)


class Hero(QtWidgets.QFrame):
    """The banner. Paints a wallpaper with a dark scrim so white text stays
    legible on whichever image is present -- the set ships several and a user
    may replace them."""

    def __init__(self, image_paths):
        super().__init__()
        self.setObjectName("hero")
        self.setFixedHeight(150)
        self._pixmap = None
        self._cache = None          # scaled+scrimmed, keyed by _cache_size
        self._cache_size = None
        for path in image_paths:
            if path and os.path.exists(path):
                pm = QtGui.QPixmap(path)
                if not pm.isNull():
                    self._pixmap = pm
                    break

    def _render(self, size: QtCore.QSize) -> QtGui.QPixmap:
        """Scale and scrim once per size, not once per repaint.

        THE FIRST VERSION RESCALED THE SOURCE ON EVERY paintEvent. The
        wallpapers are ~2 MB, 1024x1536 PNGs, and a smooth scale of one of
        those is expensive; doing it on every expose, on a machine with no GPU
        where the whole desktop is composited on the CPU, was enough to make a
        VM stop responding. Qt repaints far more often than it resizes, so
        this is the difference between once and hundreds of times.
        """
        out = QtGui.QPixmap(size)
        painter = QtGui.QPainter(out)
        painter.setRenderHint(QtGui.QPainter.SmoothPixmapTransform)
        scaled = self._pixmap.scaled(size, QtCore.Qt.KeepAspectRatioByExpanding,
                                     QtCore.Qt.SmoothTransformation)
        x = (scaled.width() - size.width()) // 2
        y = (scaled.height() - size.height()) // 3
        painter.drawPixmap(QtCore.QRect(QtCore.QPoint(0, 0), size), scaled,
                           QtCore.QRect(x, y, size.width(), size.height()))
        # The scrim is not decoration: without it the hero text is unreadable
        # on a bright wallpaper, and the wallpaper is user-replaceable so no
        # fixed text colour is safe on its own.
        painter.fillRect(QtCore.QRect(QtCore.QPoint(0, 0), size),
                         QtGui.QColor(6, 20, 36, 150))
        painter.end()
        return out

    def paintEvent(self, _event):
        painter = QtGui.QPainter(self)
        rect = self.rect()
        if self._pixmap is not None:
            if self._cache is None or self._cache_size != rect.size():
                self._cache = self._render(rect.size())
                self._cache_size = rect.size()
            painter.drawPixmap(0, 0, self._cache)
        else:
            gradient = QtGui.QLinearGradient(0, 0, rect.width(), rect.height())
            gradient.setColorAt(0.0, QtGui.QColor("#0d2f52"))
            gradient.setColorAt(1.0, QtGui.QColor("#1d7fd0"))
            painter.fillRect(rect, gradient)
