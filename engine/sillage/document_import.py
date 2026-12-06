"""Bounded, offline extraction of DOCX body text; never extracts ZIP members."""
from __future__ import annotations

import os
import json
from pathlib import Path
import stat
import xml.etree.ElementTree as ET
import zipfile
import zlib

MAX_FILE_BYTES = 32 * 1024 * 1024
MAX_ENTRIES = 2048
MAX_ARCHIVE_BYTES = 128 * 1024 * 1024
MAX_XML_BYTES = 8 * 1024 * 1024
MAX_TEXT_CHARACTERS = 500_000
MAX_RESULT_BYTES = 15 * 1024 * 1024  # Leave room in the client’s 16 MiB response frame.
MAX_ELEMENTS = 100_000
MAX_DEPTH = 128
WORD_NAMESPACES = {
    "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
    "http://purl.oclc.org/ooxml/wordprocessingml/main",
}
MC_NAMESPACE = "http://schemas.openxmlformats.org/markup-compatibility/2006"


class DocumentImportError(ValueError):
    def __init__(self, message: str, code: str = "DOCUMENT_IMPORT_FAILED"):
        super().__init__(message)
        self.code = code


class _SafeTree(ET.TreeBuilder):
    def __init__(self):
        super().__init__()
        self.count = self.depth = 0

    def start(self, tag, attrs):
        self.count += 1
        self.depth += 1
        if self.count > MAX_ELEMENTS or self.depth > MAX_DEPTH:
            raise DocumentImportError("Structure DOCX trop complexe. Exportez une version texte plus courte.")
        return super().start(tag, attrs)

    def end(self, tag):
        result = super().end(tag)
        self.depth -= 1
        return result

    def doctype(self, name, pubid, system):
        # Parser callback also covers UTF-16 XML: byte-string scans do not.
        raise DocumentImportError("Les déclarations DTD et les entités ne sont pas autorisées dans un DOCX.")


def _word_tag(element):
    if element.tag.startswith("{"):
        namespace, name = element.tag[1:].split("}", 1)
        if namespace in WORD_NAMESPACES:
            return name
    return ""


def _attr(node, name='val'):
    if node is None:
        return None
    return next((node.attrib.get('{' + ns + '}' + name) for ns in WORD_NAMESPACES if '{' + ns + '}' + name in node.attrib), None)


def _child(node, name):
    return next((c for c in node if _word_tag(c) == name), None) if node is not None else None


def _run_style(props):
    result = {}
    if props is None:
        return result
    for node in props:
        kind = _word_tag(node)
        value = _attr(node)
        if kind in {'b', 'i', 'u', 'strike'}:
            result[{'b': 'bold', 'i': 'italic', 'u': 'underline', 'strike': 'strikethrough'}[kind]] = value not in ('0', 'false', 'off', 'none')
        elif kind == 'rFonts':
            family = _attr(node, 'ascii') or _attr(node, 'hAnsi')
            if family and len(family.encode('utf-8')) <= 200 and not any(ord(c) < 32 or 0x7F <= ord(c) <= 0x9F for c in family):
                result['fontFamily'] = family
        elif kind == 'sz':
            try:
                size = int(value) / 2
                if 6 <= size <= 144:
                    result['fontSize'] = size
            except (TypeError, ValueError):
                pass
        elif kind == 'color' and value and len(value) == 6 and all(c in '0123456789abcdefABCDEF' for c in value):
            result['foregroundColor'] = '#' + value.upper()
    return result


def _paragraph_style(props):
    result = {}
    if props is None:
        return result
    alignment = _attr(_child(props, 'jc'))
    if alignment in ('left', 'start', 'right', 'end', 'center', 'both', 'distribute'):
        result['alignment'] = {'start': 'left', 'end': 'right', 'both': 'justified', 'distribute': 'justified'}.get(alignment, alignment)
    level = _attr(_child(props, 'outlineLvl'))
    if level is not None and level.isdigit() and 0 <= int(level) <= 9:
        # Levels outside our six headings explicitly cancel inherited headings.
        result['headingLevel'] = int(level) + 1 if int(level) <= 5 else None
    return result


class _Styles:
    def __init__(self, styles=None, numbering=None):
        self.styles = {}
        self.default_run = {}
        self.default_paragraph = {}
        self.numbers = {}
        self.normal = None
        if styles is not None:
            defaults = _child(styles, 'docDefaults')
            self.default_run = _run_style(_child(_child(defaults, 'rPrDefault'), 'rPr'))
            self.default_paragraph = _paragraph_style(_child(_child(defaults, 'pPrDefault'), 'pPr'))
            for node in styles:
                if _word_tag(node) == 'style' and _attr(node, 'styleId'):
                    self.styles[_attr(node, 'styleId')] = node
            self.normal = next((key for key, node in self.styles.items() if _attr(node, 'type') == 'paragraph' and _attr(node, 'default') in ('1', 'true')), None)
        if numbering is not None:
            abstract = {}
            for node in numbering:
                if _word_tag(node) == 'abstractNum':
                    abstract[_attr(node, 'abstractNumId')] = {
                        (_attr(level, 'ilvl') or '0'): (None if _attr(_child(level, 'numFmt')) == 'none'
                                                      else 'bullet' if _attr(_child(level, 'numFmt')) == 'bullet' else 'ordered')
                        for level in node if _word_tag(level) == 'lvl'}
            for node in numbering:
                if _word_tag(node) == 'num':
                    self.numbers[_attr(node, 'numId')] = abstract.get(_attr(_child(node, 'abstractNumId')), {})
    def resolve(self, key, base_run=None):
        chain = []
        seen = set()
        while key in self.styles and key not in seen and len(chain) < 32:
            seen.add(key)
            node = self.styles[key]
            chain.append(node)
            key = _attr(_child(node, 'basedOn'))
        run, paragraph = dict(base_run or {}), {}
        for node in reversed(chain):
            for name, value in _run_style(_child(node, 'rPr')).items():
                # OOXML toggles in style definitions differ from direct run
                # formatting: true inverts the inherited state, false leaves it.
                if name in {'bold', 'italic', 'strikethrough'}:
                    if value:
                        run[name] = not run.get(name, False)
                else:
                    run[name] = value
            paragraph.update(_paragraph_style(_child(node, 'pPr')))
            num = self.numbering(_child(node, 'pPr'), paragraph)
            paragraph.update(num)
        return run, paragraph

    def numbering(self, props, inherited=None):
        inherited = inherited or {}
        num = _child(props, 'numPr')
        if num is None:
            return {}
        number = _attr(_child(num, 'numId'))
        if number == '0':
            return {'listKind': None, 'listLevel': None, '_numberID': None}
        number = number or inherited.get('_numberID')
        if number is None:
            return {}
        level = _attr(_child(num, 'ilvl')) or str(inherited.get('listLevel') or 0)
        kind = self.numbers.get(number, {}).get(level, 'ordered')
        depth = min(8, max(0, int(level))) if level.isdigit() else 0
        return {'listKind': kind, 'listLevel': depth if kind else None, '_numberID': number}


def _extract(root, styles=None):
    if _word_tag(root) != 'document':
        raise DocumentImportError('Le document Word principal est invalide.')
    bodies = [child for child in root if _word_tag(child) == 'body']
    if len(bodies) != 1:
        raise DocumentImportError('Le corps du document Word est absent ou ambigu.')
    styles = styles or _Styles()
    warnings = ['Styles courants conservés ; pagination, tableaux éditables et styles avancés non reproduits.']
    parts, spans, paragraph_records = [], [], []
    count = offset = 0
    last_structural = False
    observed = set()

    def add(value, style=None, *, structural=False):
        nonlocal count, offset, last_structural
        if not value:
            return
        count += len(value)
        if count > MAX_TEXT_CHARACTERS + 1:
            raise DocumentImportError('Le texte DOCX dépasse 500 000 caractères. Importez un extrait plus court.')
        length = len(value.encode('utf-16-le')) // 2
        if value and style:
            if spans and spans[-1]['start'] + spans[-1]['length'] == offset and spans[-1]['style'] == style:
                spans[-1]['length'] += length
            else:
                spans.append({'start': offset, 'length': length, 'style': dict(style)})
                if len(spans) > 20_000:
                    raise DocumentImportError('Trop de styles DOCX : importez un extrait plus court.')
        parts.append(value)
        last_structural = structural
        offset += length

    def trim_ending(character):
        nonlocal count, offset, last_structural
        if parts and last_structural and parts[-1] == character:
            parts.pop(); count -= 1; offset -= 1
            last_structural = False
            while spans and spans[-1]['start'] >= offset:
                spans.pop()
            if spans and spans[-1]['start'] + spans[-1]['length'] > offset:
                spans[-1]['length'] = offset - spans[-1]['start']

    def visit(node, run=None):
        if node.tag == '{' + MC_NAMESPACE + '}AlternateContent':
            # No OOXML extension namespace is implemented here. The fallback
            # is the sole supported branch, never an addition to each Choice.
            observed.add('alternative')
            fallback = next((child for child in node if child.tag == '{' + MC_NAMESPACE + '}Fallback'), None)
            if fallback is not None:
                for child in fallback:
                    visit(child, run)
            return
        kind = _word_tag(node)
        if kind in {'pPr', 'rPr', 'tblPr', 'tblGrid', 'trPr', 'tcPr', 'sdtPr', 'sdtEndPr'}:
            return
        if kind in {'del', 'moveFrom'}:
            observed.add('tracked'); return
        if kind in {'ins', 'moveTo'}:
            observed.add('tracked')
        if kind in {'drawing', 'pict', 'object', 'altChunk'}:
            observed.add('images'); return
        if kind in {'footnoteReference', 'endnoteReference'}:
            observed.add('notes'); return
        if kind in {'commentReference', 'commentRangeStart', 'commentRangeEnd'}:
            observed.add('comments'); return
        if kind == 'p':
            props = _child(node, 'pPr')
            style_id = _attr(_child(props, 'pStyle'))
            inherited_run, inherited_paragraph = styles.resolve(style_id if style_id in styles.styles else styles.normal, styles.default_run)
            run = inherited_run
            paragraph = {**styles.default_paragraph, **inherited_paragraph, **_paragraph_style(props)}
            paragraph.update(styles.numbering(props, paragraph))
            if 'headingLevel' not in paragraph and style_id:
                match = __import__('re').fullmatch(r'(?:Heading|Titre|heading)[ _]?([1-6])', style_id)
                if match:
                    paragraph['headingLevel'] = int(match[1])
            paragraph = {key: value for key, value in paragraph.items() if value is not None and not key.startswith('_')}
            paragraph_records.append({'start': offset, 'properties': paragraph})
        elif kind == 'r':
            props = _child(node, 'rPr')
            inherited_run, _ = styles.resolve(_attr(_child(props, 'rStyle')), run)
            run = {**inherited_run, **_run_style(props)}
        if kind == 't':
            add(node.text or '', run); return
        if kind in {'tab', 'ptab'}:
            add('\t', run); return
        if kind in {'br', 'cr'}:
            add('\n', run); return
        if kind == 'noBreakHyphen':
            add('\u2011', run)
        elif kind == 'softHyphen':
            add('\u00ad', run)
        for child in node:
            visit(child, run)
        if kind == 'p':
            deleted_mark = any(_word_tag(change) == 'del' for props in node if _word_tag(props) == 'pPr' for rp in props if _word_tag(rp) == 'rPr' for change in rp)
            if deleted_mark:
                observed.add('tracked')
            else:
                add('\n', {**(run or {}), **_run_style(_child(_child(node, 'pPr'), 'rPr'))}, structural=True)
        elif kind == 'tc':
            trim_ending('\n'); add('\t', structural=True)
        elif kind == 'tr':
            trim_ending('\t'); add('\n', structural=True)

    visit(bodies[0])
    trim_ending('\n')
    if count > MAX_TEXT_CHARACTERS:
        raise DocumentImportError('Le texte DOCX dépasse 500 000 caractères. Importez un extrait plus court.')
    text = ''.join(parts)
    paragraphs = []
    start = 0
    record_index = 0
    for line in text.split('\n'):
        while record_index + 1 < len(paragraph_records) and paragraph_records[record_index + 1]['start'] <= start:
            record_index += 1
        length = len(line.encode('utf-16-le')) // 2 + (1 if start + len(line.encode('utf-16-le')) // 2 < offset else 0)
        props = paragraph_records[record_index]['properties'] if paragraph_records else {}
        if props:
            paragraphs.append({'start': start, 'length': length, **props})
        start += length
    if len(paragraphs) > 20_000:
        raise DocumentImportError('Trop de paragraphes mis en forme : importez un extrait plus court.')
    messages = {
        'tracked': 'Modifications suivies : suppressions ignorées, insertions conservées.',
        'images': 'Images, objets et contenus incorporés ignorés ; aucun contenu externe n’est chargé.',
        'notes': 'Notes de bas de page et de fin non importées.',
        'comments': 'Commentaires non importés.',
        'alternative': 'Contenus alternatifs Word : seule la version de repli est importée ; variantes étendues ignorées.',
    }
    warnings.extend(messages[key] for key in messages if key in observed)
    return text, warnings, {'sourceText': text, 'spans': spans, 'paragraphs': paragraphs}


def import_document(path: str) -> dict:
    """Read the explicitly selected local .docx, or raise an actionable ValueError.

    No relationships, macros or external parts are read. Styles and numbering
    use the same bounded XML parser as the body. Limits
    apply even to ignored members' declared sizes; actual main XML is bounded.
    """
    if not isinstance(path, str) or not path or "\x00" in path:
        raise DocumentImportError("Choisissez un fichier DOCX local valide.")
    source = Path(path)
    if source.suffix.lower() != ".docx":
        raise DocumentImportError("Choisissez un fichier .docx ; convertissez les anciens fichiers .doc dans votre traitement de texte.")
    try:
        # Open nonblocking so a selected FIFO/device cannot stall the engine.
        descriptor = os.open(source, os.O_RDONLY | os.O_NONBLOCK)
        with os.fdopen(descriptor, "rb") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_FILE_BYTES:
                raise DocumentImportError("Choisissez un fichier DOCX ordinaire de 32 Mio au maximum.")
            with zipfile.ZipFile(stream) as archive:
                entries = archive.infolist()
                if len(entries) > MAX_ENTRIES or sum(item.file_size for item in entries) > MAX_ARCHIVE_BYTES:
                    raise DocumentImportError("Archive DOCX trop volumineuse ou contenant trop de fichiers.")
                if any(item.flag_bits & 1 for item in entries):
                    raise DocumentImportError("DOCX chiffré : enregistrez une copie sans mot de passe avant l’import.")
                if len({item.filename for item in entries}) != len(entries):
                    raise DocumentImportError("Archive DOCX ambiguë : fichiers internes dupliqués.")
                try:
                    document = archive.getinfo("word/document.xml")
                except KeyError:
                    raise DocumentImportError("Ce fichier ne contient pas de document DOCX Word valide.") from None
                if document.file_size > MAX_XML_BYTES:
                    raise DocumentImportError("Le XML du DOCX dépasse 8 Mio. Importez un extrait plus court.")
                with archive.open(document) as member:
                    xml = member.read(MAX_XML_BYTES + 1)
                if len(xml) > MAX_XML_BYTES:
                    raise DocumentImportError("Le XML du DOCX dépasse 8 Mio.")
                root = ET.fromstring(xml, parser=ET.XMLParser(target=_SafeTree()))
                def secondary(name):
                    if name not in archive.namelist():
                        return None
                    item = archive.getinfo(name)
                    if item.file_size > MAX_XML_BYTES:
                        raise DocumentImportError("Le XML des styles DOCX dépasse 8 Mio.")
                    with archive.open(item) as member:
                        data = member.read(MAX_XML_BYTES + 1)
                    if len(data) > MAX_XML_BYTES:
                        raise DocumentImportError("Le XML des styles DOCX dépasse 8 Mio.")
                    return ET.fromstring(data, parser=ET.XMLParser(target=_SafeTree()))
                styles = _Styles(secondary("word/styles.xml"), secondary("word/numbering.xml"))
                text, warnings, formatting = _extract(root, styles)
                names = {item.filename for item in entries}
                if any(name in names for name in ("word/footnotes.xml", "word/endnotes.xml")) and not any("Notes de" in item for item in warnings):
                    warnings.append("Notes de bas de page et de fin non importées.")
                if "word/comments.xml" in names and "Commentaires non importés." not in warnings:
                    warnings.append("Commentaires non importés.")
                if any(name.startswith("word/media/") for name in names) and not any("Images," in item for item in warnings):
                    warnings.append("Images et médias non importés.")
                if any(name.endswith("vbaProject.bin") for name in names):
                    warnings.append("Macros ignorées et jamais exécutées.")
                if any(name.startswith(("word/header", "word/footer")) for name in names):
                    warnings.append("En-têtes et pieds de page non importés.")
                result = {"text": text, "format": "docx", "warnings": warnings, "formatting": formatting}
                if len(json.dumps(result, ensure_ascii=True).encode('utf-8')) > MAX_RESULT_BYTES:
                    raise DocumentImportError("Le texte et ses styles dépassent la limite d’import. Importez un extrait plus court.")
                return result
    except DocumentImportError:
        raise
    except (OSError, ValueError, zipfile.BadZipFile, zipfile.LargeZipFile, RuntimeError, NotImplementedError, EOFError, zlib.error, ET.ParseError) as error:
        raise DocumentImportError("Impossible de lire ce DOCX. Vérifiez son accès et ouvrez-le dans votre traitement de texte pour enregistrer une copie valide.") from error
