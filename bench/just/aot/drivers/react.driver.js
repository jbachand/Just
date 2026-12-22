var h = React.createElement;
function Item(props) { return h('li', { className: props.on ? 'on' : 'off' }, props.children); }
var tree = h('ul', { id: 'list' }, [1, 2, 3].map(function (n) { return h(Item, { key: n, on: n % 2 == 1 }, 'item ' + n); }));
out(React.version + ' ' + React.isValidElement(tree) + ' ' + tree.type + ' ' + tree.props.id + ' ' + React.Children.count(tree.props.children));
out(React.Children.map(tree.props.children, function (c) { return c.key + ':' + c.type.name + ':' + c.props.on; }).join());
var clone = React.cloneElement(tree, { id: 'other', 'data-x': 1 }); out(clone.props.id + clone.props['data-x'] + (clone.props.children === tree.props.children));
var Ctx = React.createContext('dflt'); var L = React.lazy(function () { return Promise.resolve({ default: Item }); });
out(typeof Ctx.Provider + ' ' + typeof React.memo(Item) + ' ' + typeof React.forwardRef(function (p, r) { return null; }) + ' ' + typeof L + ' ' + Object.keys(React).length);
try { React.useState(0); } catch (e) { out('hook outside render: ' + e.constructor.name); }
