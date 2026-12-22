// requires: react.production.min.js
out(typeof ReactDOM + ' ' + (typeof ReactDOM == 'object' ? ReactDOM.version + ' ' + Object.keys(ReactDOM).sort().join() : ''));
