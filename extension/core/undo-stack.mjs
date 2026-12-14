/**
 * Pure ES module: Single-step Undo stack for DoraZoom Visual AI Inspector.
 * - clear() and applyBatchRedactions() are each 1-step undoable (no confirmation modals).
 * - reset() cleanly isolates overlay sessions.
 */

function deepClone(value) {
  if (typeof structuredClone === 'function') {
    return structuredClone(value);
  }
  return JSON.parse(JSON.stringify(value));
}

export class UndoStack {
  /**
   * @param {Array<object>} [initialState]
   * @param {number} [maxDepth]
   */
  constructor(initialState = [], maxDepth = 100) {
    this._maxDepth = Math.max(1, maxDepth);
    this._state = deepClone(Array.isArray(initialState) ? initialState : []);
    this._undoHistory = [];
    this._redoHistory = [];
  }

  _recordSnapshot() {
    this._undoHistory.push(deepClone(this._state));
    if (this._undoHistory.length > this._maxDepth) {
      this._undoHistory.shift();
    }
    this._redoHistory.length = 0;
  }

  /**
   * Returns a safe cloned copy of the current annotation list.
   * @returns {Array<object>}
   */
  getState() {
    return deepClone(this._state);
  }

  /**
   * Adds a single annotation as one undoable step.
   * @param {object} item
   * @returns {Array<object>}
   */
  push(item) {
    if (!item || typeof item !== 'object') return this.getState();
    this._recordSnapshot();
    this._state.push(deepClone(item));
    return this.getState();
  }

  /**
   * Appends a batch of redaction items in a SINGLE undoable step.
   * @param {Array<object>} redactions
   * @returns {{ added: number, state: Array<object> }}
   */
  applyBatchRedactions(redactions) {
    if (!Array.isArray(redactions) || redactions.length === 0) {
      return { added: 0, state: this.getState() };
    }
    const valid = redactions.filter((r) => r && typeof r === 'object');
    if (valid.length === 0) {
      return { added: 0, state: this.getState() };
    }
    this._recordSnapshot();
    for (const item of valid) {
      this._state.push(deepClone(item));
    }
    return { added: valid.length, state: this.getState() };
  }

  /**
   * Clears all annotations in a SINGLE undoable step (zero confirmation modal).
   * @returns {{ cleared: number, state: Array<object> }}
   */
  clear() {
    if (this._state.length === 0) {
      return { cleared: 0, state: this.getState() };
    }
    const cleared = this._state.length;
    this._recordSnapshot();
    this._state = [];
    return { cleared, state: this.getState() };
  }

  /**
   * Reverts the last operation in a single step.
   * @returns {{ ok: boolean, state: Array<object> }}
   */
  undo() {
    if (this._undoHistory.length === 0) {
      return { ok: false, state: this.getState() };
    }
    this._redoHistory.push(deepClone(this._state));
    this._state = this._undoHistory.pop();
    return { ok: true, state: this.getState() };
  }

  /**
   * Re-applies the last undone operation.
   * @returns {{ ok: boolean, state: Array<object> }}
   */
  redo() {
    if (this._redoHistory.length === 0) {
      return { ok: false, state: this.getState() };
    }
    this._undoHistory.push(deepClone(this._state));
    this._state = this._redoHistory.pop();
    return { ok: true, state: this.getState() };
  }

  /**
   * Completely isolates sessions by clearing state and all undo/redo history.
   */
  reset() {
    this._state = [];
    this._undoHistory = [];
    this._redoHistory = [];
  }

  canUndo() {
    return this._undoHistory.length > 0;
  }

  canRedo() {
    return this._redoHistory.length > 0;
  }

  depth() {
    return this._undoHistory.length;
  }
}

/**
 * Convenience factory.
 * @param {Array<object>} [initialState]
 * @param {number} [maxDepth]
 * @returns {UndoStack}
 */
export function createUndoStack(initialState = [], maxDepth = 100) {
  return new UndoStack(initialState, maxDepth);
}
