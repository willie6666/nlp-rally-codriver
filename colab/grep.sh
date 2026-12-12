%%bash
grep -n "task 108 \|task 111 " /content/models/server-8081.log | grep -v print_timing | head -30; echo ====; grep -i -n -E "checkpoint|memory_seq|seq_rm|recurr|restor" /content/models/server-8081.log | head -15
