'use strict';

const ordinalQueryData = /*__ORDINAL_QUERY_DATA__*/;
const ordinalWhitespace = new Set(ordinalQueryData.trim);
let ordinalCaseKeys;

function ordinalCaseKey(unit) {
 if (unit >= 97 && unit <= 122) return unit - 32;
 return ordinalCaseKeys.get(unit) ?? unit;
}

function windowsOrdinalQuery(input) {
 const scalars = [...input].map(char => char.codePointAt(0));
 let first = 0, last = scalars.length;
 while (first < last && ordinalWhitespace.has(scalars[first])) first++;
 while (first < last && ordinalWhitespace.has(scalars[last - 1])) last--;
 if (first === last) return null;
 if (!ordinalCaseKeys) {
  ordinalCaseKeys = new Map();
  for (const [start, end, step, delta] of ordinalQueryData.cases) {
   for (let code = start; code <= end; code += step) ordinalCaseKeys.set(code, code + delta);
  }
 }
 const needle = scalars.slice(first, last).map(ordinalCaseKey);
 const prefix = new Uint32Array(needle.length);
 for (let index = 1, shared = 0; index < needle.length; index++) {
  while (shared && needle[index] !== needle[shared]) shared = prefix[shared - 1];
  if (needle[index] === needle[shared]) shared++;
  prefix[index] = shared;
 }
 return text => {
  let matched = 0;
  for (const char of text ?? '') {
   const key = ordinalCaseKey(char.codePointAt(0));
   while (matched && needle[matched] !== key) matched = prefix[matched - 1];
   if (needle[matched] === key && ++matched === needle.length) return true;
  }
  return false;
 };
}
