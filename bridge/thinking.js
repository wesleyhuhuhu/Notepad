'use strict';
// How much a model thinks before it answers: the levels each model has, and the one each person picked
// for it (none picked: the model's own usual level, so nothing is asked for).
// The level stands near the start of what a model reads, so after a change it reads a conversation
// again from the start, once.

const fs = require('fs');

const ORDER = ['none', 'low', 'medium', 'high', 'xhigh', 'max'];

module.exports = function thinking(file, httpError, log = () => {}) {
  let data = {};
  try {
    data = JSON.parse(fs.readFileSync(file, 'utf8')) || {};
  } catch (e) {
    if (e.code !== 'ENOENT') log(`Thinking levels: starting again, ${file} can't be read (${e.message})`);
  }
  const part = (x) => Object.assign(Object.create(null), x && typeof x === 'object' ? x : null);
  const models = part(data.models); // id -> { levels, usual }, kept because a model tells them only while its server runs
  const people = part(data.people); // user id -> { model: level }

  function save() {
    try {
      fs.writeFileSync(file + '.tmp', JSON.stringify({ models, people }));
      fs.renameSync(file + '.tmp', file);
    } catch (e) {
      log(`Thinking levels: couldn't be saved (${e.message})`);
    }
  }
  // The levels a model can be set to, least thinking first. Null if there's nothing to choose.
  const of = (model) => (models[model] && models[model].levels.length > 1 ? models[model] : null);
  function level(who, model) {
    const m = of(model);
    const l = m && people[who] && people[who][model];
    return l && l !== m.usual && m.levels.includes(l) ? l : null;
  }

  return {
    level,
    // What a model's server says about it.
    learn(model, r) {
      const levels = ORDER.filter((l) => Array.isArray(r.supported_efforts) && r.supported_efforts.includes(l));
      const now = { levels, usual: levels.includes(r.default_effort) ? r.default_effort : null };
      if (JSON.stringify(models[model]) === JSON.stringify(now)) return;
      models[model] = now;
      save();
    },
    // For the website: { levels, usual, now }, or nothing.
    show(who, model) {
      const m = of(model);
      return m ? { ...m, now: level(who, model) || m.usual } : undefined;
    },
    pick(who, model, l) {
      const m = of(model);
      if (!m) throw httpError(400, 'This model has no thinking levels.');
      if (!m.levels.includes(l)) throw httpError(400, `Pick one of: ${m.levels.join(', ')}.`);
      const mine = (people[who] = part(people[who]));
      if (l === m.usual) delete mine[model]; else mine[model] = l;
      save();
      return this.show(who, model);
    },
    // Puts a level in a request to a model.
    ask(route, body, l) {
      if (!l) return body;
      if (route !== '/v1/messages') return { ...body, reasoning_effort: l };
      // Codepad's small side jobs turn thinking off themselves.
      if (!body.thinking || body.thinking.type === 'disabled') return body;
      const { effort, ...rest } = body.output_config || {};
      if (l !== 'none') return { ...body, output_config: { ...rest, effort: l } };
      const { output_config, ...without } = body;
      return { ...without, thinking: { type: 'disabled' }, ...(Object.keys(rest).length ? { output_config: rest } : {}) };
    },
  };
};
