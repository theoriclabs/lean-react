// Stage beside App.mjs so both modules use the same runtime and foreign registry.
import * as React from 'react';
import { ctor, fromBool, registerForeign, runAction, runtime } from './runtime/leanjs-react.mjs';

/**
 * The frozen contract of the `leanreact.code_editor` foreign widget (LeanReact v0.6,
 * `LeanReact.Widgets.CodeEditor`). This adapter decodes the Lean records below by field
 * position, so these lists must match the Lean structures exactly. Removing, reordering or
 * retyping a field, or changing what a field or operation means, is a breaking change: ship a new
 * adapter registered as `leanreact.code_editor@2` and keep this one until it is removed.
 * `tests/domain/widgets.test.mjs` checks these lists against the compiled Lean structures.
 */
export const codeEditorContract = Object.freeze({
  id: 'leanreact.code_editor',
  props: Object.freeze(['language', 'initialValue', 'readOnly', 'annotations', 'onChange', 'onLineClick',
    'onSubmitShortcut', 'ariaLabel', 'rows']),
  annotation: Object.freeze(['line', 'message', 'severity', 'heatBps']),
  ops: Object.freeze(['getValue', 'setValue', 'setLanguage', 'setAnnotations', 'revealLine']),
});

const option = value => value.tag === 'Option.some' ? value.fields[0] : undefined;
/** Name a Lean record's fields by the frozen layout; a Lean build with another layout fails loudly. */
function fields(names, value, record) {
  if (value?.fields?.length !== names.length)
    throw new TypeError(`${codeEditorContract.id}: ${record} has ${value?.fields?.length} fields, the adapter expects ${names.length}; ` +
      `a changed layout needs a new adapter registered as ${codeEditorContract.id}@2`);
  return Object.fromEntries(names.map((name, index) => [name, value.fields[index]]));
}
const annotationProps = values => values.map(value => {
  const {line, message, severity, heatBps: heat} = fields(codeEditorContract.annotation, value, 'LineAnnotation');
  const bps = option(heat);
  return {line, message, severity, heat: bps === undefined ? undefined : Number(bps > 10000n ? 10000n : bps)};
});
const annotationKey = annotations => JSON.stringify(annotations.map(a => [String(a.line), a.message, a.severity, a.heat]));

function CodeEditor({ref, language, initialValue, readOnly, annotations, onChange, onLineClick,
  onSubmitShortcut, ariaLabel, rows}) {
  const area = React.useRef(null);
  const initial = React.useRef(initialValue);
  const [mode, setMode] = React.useState(language);
  const [notes, setNotes] = React.useState(annotations);
  React.useEffect(() => setMode(language), [language]);
  const notesKey = annotationKey(annotations);
  React.useEffect(() => setNotes(annotations), [notesKey]);

  React.useImperativeHandle(ref, () => ({
    getValue: () => area.current.value,
    setValue(value) {
      const field = area.current;
      if (field.value === value) return;
      field.value = value;
      if (onChange) return runAction(onChange(field.value));
    },
    setLanguage: setMode,
    setAnnotations: setNotes,
    revealLine(line) {
      const field = area.current;
      const lines = field.value.split('\n');
      const index = line < 1n ? 0 : line > BigInt(lines.length) ? lines.length - 1 : Number(line) - 1;
      let start = 0;
      for (let i = 0; i < index; i++) start += lines[i].length + 1;
      const lineHeight = parseFloat(field.ownerDocument.defaultView.getComputedStyle(field).lineHeight) || 20;
      field.setSelectionRange(start, start + lines[index].length);
      field.scrollTop = Math.max(0, index * lineHeight - field.clientHeight / 2);
    },
  }), [onChange]);

  const onInput = onChange && runtime.event(onChange, event => event.currentTarget.value);
  const clickLine = onLineClick && runtime.event(onLineClick, event => {
    const field = event.currentTarget;
    return BigInt(field.value.slice(0, field.selectionStart).split('\n').length);
  });
  const submit = onSubmitShortcut && runtime.onPress(onSubmitShortcut);
  const e = React.createElement;
  return e('div', null,
    e('textarea', {
      ref: area, defaultValue: initial.current, spellCheck: false, readOnly, rows, wrap: 'off',
      style: {fontFamily: 'monospace'}, 'aria-label': ariaLabel,
      'data-language': mode, onInput, onClick: clickLine,
      onKeyDown: submit && (event => {
        if (event.defaultPrevented || event.nativeEvent.isComposing || event.key !== 'Enter' ||
            !(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey) return;
        event.preventDefault();
        event.stopPropagation();
        if (!event.repeat) submit(event);
      }),
    }),
    e('ul', {hidden: notes.length === 0, 'aria-label': 'Line annotations'},
      notes.map(({line, message, severity, heat}, index) => e('li', {key: index},
        e('button', {
          type: 'button', 'data-line': String(line), 'data-severity': severity,
          onClick: onLineClick && runtime.event(onLineClick, () => line),
        }, `Line ${line}: ${message}`, heat === undefined ? null : e('meter', {max: 10000, value: heat}))))));
}

export function registerCodeEditor() {
  registerForeign(codeEditorContract.id, {
    component: CodeEditor,
    props: value => {
      const {language, initialValue, readOnly, annotations, onChange, onLineClick, onSubmitShortcut, ariaLabel, rows} =
        fields(codeEditorContract.props, value, 'CodeEditorProps');
      return {language, initialValue, readOnly: fromBool(readOnly), annotations: annotationProps(annotations),
        onChange: option(onChange), onLineClick: option(onLineClick), onSubmitShortcut: option(onSubmitShortcut), ariaLabel, rows: String(rows)};
    },
    ops: invoke => {
      const operations = {
        getValue: invoke('getValue', [], value => value),
        setValue: value => invoke('setValue', [value]),
        setLanguage: language => invoke('setLanguage', [language]),
        setAnnotations: annotations => invoke('setAnnotations', [annotationProps(annotations)]),
        revealLine: line => invoke('revealLine', [line]),
      };
      return ctor('LeanReact.CodeEditorOps.mk', codeEditorContract.ops.map(name => operations[name]));
    },
  });
}
