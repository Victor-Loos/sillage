"""Deterministic, bounded OOXML export using only the standard library."""
from __future__ import annotations

import bisect
import json
import math
import os
from pathlib import Path
import re
import stat
import tempfile
from xml.sax.saxutils import escape
import zipfile
import xml.etree.ElementTree as ET

MAX_TEXT_CHARACTERS = 500_000
MAX_STYLES = 20_000
MAX_REQUEST_BYTES = 2_000_000 - 65_536
W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"


class DocumentExportError(ValueError):
    code = "DOCUMENT_EXPORT_FAILED"


def _fail(message="Mise en forme invalide : vérifiez les plages UTF-16 et les styles du document."):
    raise DocumentExportError(message)


def _integer(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _xml_text(value):
    return escape(value, {'"': '&quot;', "'": '&apos;'}).replace('\r', '&#13;')


def _valid_xml(value):
    return all(c in '\t\n\r' or 0x20 <= ord(c) <= 0xD7FF or 0xE000 <= ord(c) <= 0xFFFD or 0x10000 <= ord(c) <= 0x10FFFF for c in value)


def validate_formatting(text, formatting):
    """Validate without normalizing text or silently dropping hostile spans."""
    positions = {0: 0}
    offset = 0
    lines = []
    line_start = 0
    for index, char in enumerate(text):
        offset += 2 if ord(char) > 0xFFFF else 1
        positions[offset] = index + 1
        if char == '\n':
            lines.append((line_start, offset - line_start))
            line_start = offset
    lines.append((line_start, offset - line_start))
    if len(lines) > MAX_STYLES:
        _fail('Trop de paragraphes DOCX : exportez un extrait plus court.')
    if formatting is None:
        return positions, [], [], lines
    if not isinstance(formatting, dict) or formatting.get('sourceText') != text:
        _fail("La mise en forme appartient à une autre version du texte. Réessayez depuis le document actuel.")
    spans = formatting.get('spans', [])
    paragraphs = formatting.get('paragraphs', [])
    if not isinstance(spans, list) or not isinstance(paragraphs, list) or max(len(spans), len(paragraphs)) > MAX_STYLES:
        _fail("Trop de styles : exportez un extrait plus court.")
    allowed_lines = set(lines)
    for values, is_paragraph in [(spans, False), (paragraphs, True)]:
        end = 0
        starts = set()
        for item in values:
            if not isinstance(item, dict):
                _fail()
            start, length = item.get('start'), item.get('length')
            if not _integer(start) or not _integer(length) or length < (0 if is_paragraph else 1) or start < end or start not in positions or start + length not in positions or start in starts:
                _fail()
            end = start + length
            starts.add(start)
            if is_paragraph:
                if (start, length) not in allowed_lines:
                    _fail()
                if item.get('alignment') not in (None, 'left', 'center', 'right', 'justified') or item.get('listKind') not in (None, 'bullet', 'ordered'):
                    _fail()
                for name, low, high in [('headingLevel', 1, 6), ('listLevel', 0, 8)]:
                    value = item.get(name)
                    if value is not None and (not _integer(value) or not low <= value <= high):
                        _fail()
            else:
                style = item.get('style')
                if not isinstance(style, dict):
                    _fail()
                for key in ('bold', 'italic', 'underline', 'strikethrough'):
                    if style.get(key) is not None and not isinstance(style[key], bool):
                        _fail()
                size = style.get('fontSize')
                if size is not None and (isinstance(size, bool) or not isinstance(size, (int, float)) or not math.isfinite(size) or not 6 <= size <= 144):
                    _fail()
                family = style.get('fontFamily')
                if family is not None and (not isinstance(family, str) or not family or len(family.encode('utf-8')) > 200 or any(ord(c) < 32 or 0x7F <= ord(c) <= 0x9F for c in family) or not _valid_xml(family)):
                    _fail()
                color = style.get('foregroundColor')
                if color is not None and (not isinstance(color, str) or not re.fullmatch(r'#[0-9a-fA-F]{6}', color)):
                    _fail()
    return positions, spans, paragraphs, lines


def _run(value, style):
    props = []
    for key, tag in [('bold', 'b'), ('italic', 'i'), ('underline', 'u'), ('strikethrough', 'strike')]:
        if style.get(key) is not None:
            val = ('single' if style[key] else 'none') if key == 'underline' else ('1' if style[key] else '0')
            props.append(f'<w:{tag} w:val="{val}"/>')
    if style.get('fontFamily'):
        font = _xml_text(style['fontFamily'])
        props.append(f'<w:rFonts w:ascii="{font}" w:hAnsi="{font}" w:eastAsia="{font}" w:cs="{font}"/>')
    if style.get('fontSize') is not None:
        props.append(f'<w:sz w:val="{round(style["fontSize"] * 2)}"/>')
    if style.get('foregroundColor'):
        props.append(f'<w:color w:val="{style["foregroundColor"][1:].upper()}"/>')
    content = '<w:tab/>'.join(f'<w:t xml:space="preserve">{_xml_text(part)}</w:t>' for part in value.split('\t'))
    return '<w:r>' + ('<w:rPr>' + ''.join(props) + '</w:rPr>' if props else '') + content + '</w:r>'


def _package(text, formatting):
    positions, spans, paragraphs, lines = validate_formatting(text, formatting)
    para_by_start = {p['start']: p for p in paragraphs}
    span_starts = [span['start'] for span in spans]
    body = []
    for start, length in lines:
        p = para_by_start.get(start, {})
        props = []
        if p.get('headingLevel'):
            props.append(f'<w:pStyle w:val="Heading{p["headingLevel"]}"/>')
        if p.get('listKind'):
            props.append(f'<w:numPr><w:ilvl w:val="{p.get("listLevel") or 0}"/><w:numId w:val="{1 if p["listKind"] == "bullet" else 2}"/></w:numPr>')
        # CT_PPrBase is a sequence: numbering must precede justification.
        if p.get('alignment'):
            alignment = 'both' if p['alignment'] == 'justified' else p['alignment']
            props.append(f'<w:jc w:val="{alignment}"/>')
        end = start + length
        if length and text[positions[end] - 1] == '\n':
            end -= 1
        runs = []
        cursor = start
        index = max(0, bisect.bisect_right(span_starts, start) - 1)
        while cursor < end:
            while index < len(spans) and spans[index]['start'] + spans[index]['length'] <= cursor:
                index += 1
            span = spans[index] if index < len(spans) else None
            active = span is not None and span['start'] <= cursor
            next_end = min(end, span['start'] + span['length'] if active else span['start'] if span else end)
            runs.append(_run(text[positions[cursor]:positions[next_end]], span['style'] if active else {}))
            cursor = next_end
        # Word paragraph marks also carry run styles, relevant for empty lines.
        mark_index = bisect.bisect_right(span_starts, end) - 1
        mark_span = spans[mark_index] if mark_index >= 0 else None
        mark = mark_span['style'] if mark_span and mark_span['start'] <= end < mark_span['start'] + mark_span['length'] else None
        if mark:
            # The actual newline remains structural, never extra text.
            props.append(_run('', mark).replace('<w:r>', '').replace('</w:r>', '').split('<w:t', 1)[0])
        body.append('<w:p>' + ('<w:pPr>' + ''.join(props) + '</w:pPr>' if props else '') + ''.join(runs) + '</w:p>')
    document = f'<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="{W}"><w:body>{"".join(body)}<w:sectPr/></w:body></w:document>'
    styles = f'<w:styles xmlns:w="{W}">' + ''.join(f'<w:style w:type="paragraph" w:styleId="Heading{n}"><w:name w:val="heading {n}"/><w:pPr><w:outlineLvl w:val="{n - 1}"/></w:pPr></w:style>' for n in range(1, 7)) + '</w:styles>'
    numbering = f'<w:numbering xmlns:w="{W}">'
    for number, kind in [(1, 'bullet'), (2, 'decimal')]:
        levels = ''.join(f'<w:lvl w:ilvl="{level}"><w:start w:val="1"/><w:numFmt w:val="{kind}"/><w:lvlText w:val="{"•" if kind == "bullet" else "%" + str(level + 1) + "."}"/><w:pPr><w:ind w:left="{720 * (level + 1)}" w:hanging="360"/></w:pPr></w:lvl>' for level in range(9))
        numbering += f'<w:abstractNum w:abstractNumId="{number}">{levels}</w:abstractNum><w:num w:numId="{number}"><w:abstractNumId w:val="{number}"/></w:num>'
    numbering += '</w:numbering>'
    return {
        '[Content_Types].xml': '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/></Types>',
        '_rels/.rels': '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
        'word/document.xml': document,
        'word/styles.xml': styles,
        'word/numbering.xml': numbering,
        'word/_rels/document.xml.rels': '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>',
    }


def export_document(path: str, text: str, formatting=None) -> dict:
    if not isinstance(path, str) or not path or '\x00' in path:
        _fail('Choisissez un chemin DOCX local valide.')
    destination = Path(path)
    if not destination.is_absolute() or destination.suffix.lower() != '.docx':
        _fail('Choisissez un chemin local absolu avec l’extension .docx.')
    if not isinstance(text, str) or len(text) > MAX_TEXT_CHARACTERS or not _valid_xml(text):
        _fail('Texte DOCX invalide ou supérieur à 500 000 caractères. Exportez un extrait plus court.')
    try:
        validate_formatting(text, formatting)
        payload = json.dumps({'path': path, 'text': text, 'formatting': formatting}, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
        if len(payload) > MAX_REQUEST_BYTES:
            _fail('Le texte et ses styles dépassent la limite DOCX de 2 Mo par requête. Exportez un extrait plus court ou choisissez RTF, HTML ou TXT.')
        if destination.is_symlink() or (destination.exists() and not stat.S_ISREG(destination.stat().st_mode)):
            _fail('La destination DOCX doit être un fichier ordinaire, sans lien symbolique.')
        parts = _package(text, formatting)
        main_xml = parts['word/document.xml'].encode('utf-8')
        if len(main_xml) > 8 * 1024 * 1024 or sum(1 for _ in ET.fromstring(main_xml).iter()) > 100_000:
            _fail('Structure DOCX trop complexe : exportez un extrait plus court.')
        temporary = None
        try:
            descriptor, temporary = tempfile.mkstemp(prefix='.sillage-docx-', suffix='.tmp', dir=destination.parent)
            with os.fdopen(descriptor, 'w+b') as stream:
                with zipfile.ZipFile(stream, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
                    for name in sorted(parts):
                        item = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
                        item.compress_type = zipfile.ZIP_DEFLATED
                        item.external_attr = 0o600 << 16
                        archive.writestr(item, parts[name].encode('utf-8'))
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, destination)
            temporary = None
        finally:
            if temporary is not None:
                os.unlink(temporary)
        warnings = ['Styles pris en charge exportés ; pagination Word exacte, médias, notes et commentaires non reproduits.']
        if formatting and any(s['style'].get('fontSize') is not None and s['style']['fontSize'] * 2 != round(s['style']['fontSize'] * 2) for s in formatting.get('spans', [])):
            warnings.append('Tailles de police arrondies au demi-point Word le plus proche.')
        return {'path': str(destination), 'format': 'docx', 'warnings': warnings}
    except DocumentExportError:
        raise
    except (OSError, ValueError, OverflowError, UnicodeError, TypeError) as error:
        raise DocumentExportError('Impossible d’écrire ce DOCX. Vérifiez le dossier et les droits d’accès ; aucun document partiel n’est conservé.') from error
