"""Turns a PDF, Word, Excel, PowerPoint or EPUB file into text for the model, with MarkItDown.

read_document.py FILE [EXTENSION]   prints {"text": ...} or {"error": ...} as JSON.

Called by reader.js, one file at a time in a process of its own, which is ended if it takes too long.
Only MarkItDown's converters for these formats are used, on a file that is already open: its general
convert() also opens web addresses, looks inside any archive and can start other programs.
"""
import json
import os
import re
import sys
import warnings
import zipfile

MAX_UNPACKED = 400 * 1024 * 1024  # Office files are archives; a small one can hold far more than memory


def fail(why):
    print(json.dumps({"error": why}))
    sys.exit(0)


def cell(value, formula):
    """What a cell shows, on one line. A formula that was never worked out (a file made by a program) is shown itself."""
    v = value if value is not None else formula if isinstance(formula, str) and formula.startswith("=") else None
    if v is None:
        return ""
    if hasattr(v, "isoformat"):
        return v.isoformat(sep=" ").replace(" 00:00:00", "") if hasattr(v, "hour") and hasattr(v, "year") else v.isoformat()
    if isinstance(v, float):
        return "%.15g" % v
    return " ".join(str(v).split()).replace("|", "\\|")


def sheets(f):
    """Excel with openpyxl itself: MarkItDown's own way takes the first row for headings, writes NaN in
    empty cells, turns whole numbers into 1200.0, and is several times slower."""
    from openpyxl import load_workbook

    values = load_workbook(f, read_only=True, data_only=True)
    formulas = load_workbook(f, read_only=True)
    out = []
    for name in values.sheetnames:
        a, b = values[name], formulas[name]
        if not hasattr(a, "iter_rows"):
            continue  # a sheet that is only a chart
        a.reset_dimensions()  # what the file says about its size is often wrong
        b.reset_dimensions()
        rows, gap = [], False
        for x, y in zip(a.iter_rows(values_only=True), b.iter_rows(values_only=True)):
            row = [cell(v, w) for v, w in zip(x, y)]
            while row and not row[-1]:
                row.pop()
            if row:
                if gap and rows:
                    rows.append("")
                rows.append("| " + " | ".join(row) + " |")
            gap = not row
        out.append("## Sheet: %s\n%s" % (name, "\n".join(rows) or "(empty)"))
    return "\n\n".join(out)


def main():
    path = sys.argv[1]
    ext = (sys.argv[2] if len(sys.argv) > 2 else os.path.splitext(path)[1]).lower()
    warnings.filterwarnings("ignore")
    with open(path, "rb") as f:
        head = f.read(8)
        f.seek(0)
        if ext in (".docx", ".pptx", ".xlsx", ".epub"):
            if head.startswith(b"\xd0\xcf\x11\xe0"):
                fail("it is protected with a password, or saved in an older format with a new name")
            if not zipfile.is_zipfile(f):
                fail("it is damaged, or not really a " + ext + " file")
            f.seek(0)
            if sum(i.file_size for i in zipfile.ZipFile(f).infolist()) > MAX_UNPACKED:
                fail("it unpacks to more than 400 MB")
            f.seek(0)
        elif ext == ".pdf" and b"%PDF" not in head and b"%PDF" not in f.read(1024):
            fail("it is damaged, or not really a PDF")
        f.seek(0)

        if ext == ".xlsx":
            print(json.dumps({"text": sheets(f)}))
            return

        from markitdown import StreamInfo, converters as c

        kinds = {".pdf": c.PdfConverter, ".docx": c.DocxConverter, ".pptx": c.PptxConverter,
                 ".xls": c.XlsConverter, ".epub": c.EpubConverter}
        if ext not in kinds:
            fail("this kind of file can't be read")
        text = kinds[ext]().convert(f, StreamInfo(extension=ext, filename=os.path.basename(path))).markdown

    # Pictures inside a document come as their data; only that there was one is of use.
    text = re.sub(r"!\[([^\]]*)\]\(data:[^)]*\)", lambda m: "[picture: %s]" % (m[1].strip() or "no description"), text)
    text = re.sub(r"\n{4,}", "\n\n\n", text.replace("\r\n", "\n").replace("\x00", "")).strip()
    if ext == ".pdf" and len(re.sub(r"\s", "", text)) < 20:
        fail("there is no text in it, only pictures of pages (a scan). Screenshots or photos of the pages work")
    print(json.dumps({"text": text}))


try:
    main()
except SystemExit:
    raise
except MemoryError:
    fail("it is too big")
except Exception as e:  # what a broken file does to the libraries is anyone's guess
    name = type(e).__name__
    fail("it is protected with a password" if "Password" in name or "Encrypt" in name else "%s: %s" % (name, str(e)[:200]))
