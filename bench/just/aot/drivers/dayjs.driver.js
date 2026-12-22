var d = dayjs('2026-12-16T03:04:05.678Z');
out(d.toISOString() + ' ' + d.valueOf() + ' ' + d.isValid());
out(d.add(1, 'month').subtract(3, 'day').toISOString());
out(d.startOf('year').format('YYYY-MM-DD') + ' ' + d.endOf('month').format('DD') + ' ' + d.format('dddd MMMM D YYYY [at] HH:mm:ss.SSS Z'));
out(dayjs('2027-01-01').diff(dayjs('2026-01-01'), 'day') + ' ' + dayjs('nope').isValid() + ' ' + d.isBefore(dayjs('2030-01-01')) + ' ' + d.daysInMonth());
out(JSON.stringify(d.toJSON()) + ' ' + dayjs(0).unix() + ' ' + d.locale());
