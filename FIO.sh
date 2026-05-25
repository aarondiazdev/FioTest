##Aarón Díaz
## This script is designed to run FIO (Flexible I/O Tester) on a set of drives, either NVMe or SAS, and validate their performance.
## It takes various command-line arguments to configure the test, such as runtime, output file, I/O type, and block size.
## It detects the available drives, runs FIO on them (either simultaneously or one at a time), and checks for errors.
## Finally, it verifies if the IO performance meets a minimum threshold based on the average IO across all drives.
#!/bin/bash

function usage() {
	echo -e "\t --retest <Retest>"
	echo -e "\t -O --output <Output>"
	echo -e "\t -P <Output path (optional)>"
	echo -e "\t -M <runtime in seconds>"
	echo -e "\t -D <drive count>"
	echo -e "\t -I <IO type (read, write, randread, randwrite, rw, randrw)>"
	echo -e "\t --walk <Test each drive serially>"
	echo -e "\t --verify <Verify IO>"
	echo -e "\t --disconnect <Disconnect drives when complete>"
	echo -e "\t -F <Parameter file>"
	echo -e "\t --drive_file <Drive input file>"
	echo -e "\t --iom <IOM For to test>"
	echo -e "\t --qty <HDD quantity>"
	exit 1
}

while :
do
	case "$1" in
		-h | --help)
			usage
			;;
		--iom)	
			iom=$2
			shift 2
			;;
		--bp)
     bypass=$2
     shift 2
      ;;
    --retest)
     retest="True"
     shift 1
      ;;
		-O | --out)
			output=$2
			shift 2
			;;
		-M)
			time=$2
			shift 2
			;;
		-F)
			pfile=$2
			shift 2
			;;
		-P)
			output_path=$2
			shift 2
			;;
		-D)
			exp_drv_cnt=$2
			shift 2
			;;
		--drive_file)
			drive_file=$2
			shift 2
			;;
		--qty)
			qty_hdd=$2
			shift 2
			;;
		--walk)
			walk="true"
			shift 1
			;;
		--verify)
			verify="true"
			shift 1
			;;
		--disconnect)
			disconnect="true"
			shift 1
			;;
		-I)
			io_type=$2
			shift 2
			;;
		-*)
			usage
			;;
		*)
			break
			;;
	esac
done

if [ ! $time ] || [ ! $output ]; then
	usage
fi
devices_log=$drive_file
rm -f $output

if [ ! $qty_hdd ]; then
	echo -e "HDD quantity not specified"
fi 

if [ $pfile ]; then
	
	io_type=$(cat $pfile | grep "io_type" | awk -F'=' '{print$NF}')
	block_size=$(cat $pfile | grep "block_size" | awk -F'=' '{print$NF}')
	engine=$(cat $pfile | grep "engine" | awk -F'=' '{print$NF}')
	direct=$(cat $pfile | grep "direct" | awk -F'=' '{print$NF}')
	sync=$(cat $pfile | grep "sync" | awk -F'=' '{print$NF}')
	depth=$(cat $pfile | grep "depth" | awk -F'=' '{print$NF}')
	jobs=$(cat $pfile | grep "jobs" | awk -F'=' '{print$NF}')
	ramp_time=$(cat $pfile | grep "ramp_time" | awk -F'=' '{print$NF}')
	invalidate=$(cat $pfile | grep "invalidate" | awk -F'=' '{print$NF}')
	time_based=$(cat $pfile | grep "time_based" | awk -F'=' '{print$NF}')
	name=$(cat $pfile | grep "name" | awk -F'=' '{print$NF}')
else
	if [ ! $io_type ]; then
		io_type="randread"
		#io_type="randrw"
		#io_type="randwrite"
		echo -e "\nIO type not provided; setting IO type to $io_type\n" | tee $output
	elif [[ ! $io_type =~ ^read|write|randread|randwrite|rw|randrw ]]; then
		echo -e "\nError: IO type $io_type not valid\n" | tee -a $output
		usage
	fi
	block_size="128k"
	engine="libaio"
	depth=32
	jobs=1
	ramp_time=15
	direct=1
	invalidate=1
	time_based=1
	name="job1"
	size="1G"
fi

declare -i pct=90			
declare -i det_sas_drv_cnt=0
declare -i det_nvme_drv_cnt=0
declare -i det_drv_cnt=0
declare -a disk_files
declare -a fio_ps
declare -i cnt=0
declare -i error=0
declare -i read_cnt=0
declare -i write_cnt=0
message="" 
alldevs=""
declare -i read_avg=0
declare -i write_avg=0
declare -i high_read=0
declare -i low_read=0
declare -i high_write=0
declare -i low_write=0
declare -i io_err
declare -A read_io
declare -A write_io
declare -A xtype
declare -a drives=()
declare -a fio_ps=()
declare -A drv2ps=()
xtype['read']="READ"
xtype['write']="WRITE"
xtype['randread']="READ"
xtype['randwrite']="WRITE"
xtype['rw']="WRITE READ"
xtype['randrw']="WRITE READ"
#nvme_cmd="/export/test/bin/nvme"
nvme_cmd="nvme"

fio_version=$(fio -v)
echo -e "fio attributes\n===================\nIOType: $io_type\nBlockSize: $block_size\nIOEngine: $engine\nIODepth: $depth\nNumJobs: $jobs\nName: $name\nTest Time: $time seconds\n===================\n" | tee $output

date | tee -a $output
function check_io () {
	echo -e "Check IO"

	echo -e "\n\n\nIO minimum set to ${pct}% of Average calculated IO" | tee -a $output
	for type in ${xtype[$io_type]}
	do
		case "$type" in
              		"READ")
				read_avg=`echo "scale=0; ${read_avg}/${cnt}" |bc -l`
				read_pct=`echo "scale=0; ${read_avg}*.${pct}/1" |bc -l`	
				echo -e "\nAverage Read IO: $read_avg" | tee -a $output
				echo -e "High Read IO: $high_read" | tee -a $output
				echo -e "Low Read IO: $low_read" | tee -a $output
				for disk_fn in "${disk_files[@]}";
				do
					if [[ ${read_io[$disk_fn]} -lt $read_pct ]]; then
						echo -e "\nError: Disk $disk_fn Read IO (${read_io[$disk_fn]}) is less than ${pct}% of average Read IO ($read_pct) across all drives" | tee -a $output
						error=1
					fi
				done
				echo "Drive count (read): $read_cnt"
				if [[ $read_cnt -ne $det_drv_cnt ]]; then
					echo -e "\nError: Counted number of READ results ($read_cnt) does not match detected drive count ($det_drv_cnt)" | tee -a $output
					error=1
				fi 
                	;;
	
               		"WRITE")
				write_avg=`echo "scale=0; ${write_avg}/${cnt}" |bc -l`
				write_pct=`echo "scale=0; ${write_avg}*.${pct}/1" |bc -l`
				echo -e "\nAverage Write IO: $write_avg" | tee -a $output
				echo -e "High Write IO: $high_write" | tee -a $output
				echo -e "Low Write IO: $low_write" | tee -a $output
				for disk_fn in "${disk_files[@]}";
				do
					if [[ ${write_io[$disk_fn]} -lt $write_pct ]]; then
						echo -e "\nError: Disk $disk_fn Write IO (${write_io[$disk_fn]}) is less than 90% of average Write IO ($write_pct) across all drives" | tee -a $output
						error=1
					fi
				done
				echo "Drive count (write): $write_cnt"
				if [[ $write_cnt -ne $det_drv_cnt ]]; then
					echo -e "\nError: Counted number of WRITE results ($write_cnt) does not match detected drive count ($det_drv_cnt)" | tee -a $output
					error=1
				fi 
			;;

			-*)
				echo -e "\nCould not determine IO to process" | tee -a $output
				echo -e "\nFAIL" | tee -a $output
                                retest_chk
			;;
		esac

	done
}



rm -f /tmp/sd*
echo -e "\nKilling any existing fio processes\n" | tee -a $output
fio_ps=$(ps -aef | grep "fio " | grep -v grep | awk '{print $2}')
for job in "${fio_ps[@]}"
do
        kill -9 $job
done


if [[ $walk ]]; then
        echo -e "\nTest mode: Walk (one disk at a time)\n" | tee -a $output
else
        echo -e "\nTest mode: Simultaneous (all disks at once)\n" | tee -a $output
fi

drives=($($nvme_cmd list | grep "/dev" | awk '{print $1}'))
drives_sas=($(lsscsi -g -t | grep disk | grep sas | awk '{ print $4 '}))
det_sas_drv_cnt=${#drives_sas[@]}
det_nvme_drv_cnt=${#drives[@]}

det_drv_cnt=$(($det_sas_drv_cnt + $det_nvme_drv_cnt))

if [ $exp_drv_cnt ]; then
	if [[ $det_drv_cnt -ne $exp_drv_cnt ]]; then
		echo "Detected drive count is $det_drv_cnt" | tee -a $output
		echo "Expected drive count is $exp_drv_cnt" | tee -a $output
		echo -e "\nFAIL" | tee -a $output
			retest_chk
	else
		echo -e "Total detected drive count is $det_drv_cnt\n" | tee -a $output
	fi
else
	echo -e "Total detected drive count is $det_drv_cnt\n" | tee -a $output
fi


function FioTest() {
cnt=1 

date | tee -a $output 

devices_log=`echo "$output " | sed 's/\// /g' | awk '{print$NF}'`
devices_ioma=`echo $output | sed s/$devices_log/devices_iom_a.log/g`
devices_iomb=`echo $output | sed s/$devices_log/devices_iom_b.log/g`

if [[ $iom -eq 1 ]] || [[ $iom == "a" ]]; then 
	echo -e "*** Generanting file devices from iom a"  | tee -a $output
	# > $devices_ioma
	if [ $? != 0 ];then	
		echo "Command for generate file devices from iom a fail "
		echo -e "\nFAIL" | tee -a $output
		retest_chk
	fi
 	echo "File gerenated correctly for iom a"
	devices_iom_a=$(cat $devices_ioma | grep /dev/sd  | head -102 | awk '{print$2}')
	devices_iom_a_qty=$(cat $devices_ioma | grep -v  enclosu | grep /dev | wc -l )
	if [[ $devices_iom_a_qty -eq 204 ]] || [[ $devices_iom_a_qty -eq 102 ]];then 
		echo "Quantity HDDS IOM A : $devices_iom_a_qty "  | tee -a $output
	else 	
		echo "Quantity HDDS IOM A : $devices_iom_a_qty WRONG"  | tee -a $output
		echo -e "\nFAIL" | tee -a $output
		retest_chk
	fi
	devices=(${devices_iom_a[@]})
elif [[ $iom -eq 2 ]] || [[ $iom == "b" ]]; then 
	echo "*** Generanting file devices from iom b"
	# > $devices_iomb
	if [ $? != 0 ];then
                echo "Command for generate file devices from iom b fail "
                echo -e "\nFAIL" | tee -a $output
                retest_chk
        fi
	echo "File gerenated correctly for iom b"
	devices_iom_b=$(cat $devices_iomb | grep /dev/sd  | head -102 | awk '{print$2}')
	devices=(${devices_iom_b[@]})
	devices_iom_b_qty=$(cat $devices_iomb | grep -v  enclosu | grep /dev | wc -l )
	if [[ $devices_iom_b_qty -eq 204 ]] || [[ $devices_iom_b_qty -eq 102 ]];then 
                echo "Quantity HDDS IOM B : $devices_iom_b_qty "  | tee -a $output
        else    
                echo "Quantity HDDS IOM B : $devices_iom_b_qty WRONG"  | tee -a $output
                echo -e "\nFAIL" | tee -a $output
                retest_chk
        fi  
else 
	echo "*** Generanting file devices from iom a"
	# > $devices_ioma
	if [ $? != 0 ];then
                echo "Command for generate file devices from iom a fail "
                echo -e "\nFAIL" | tee -a $output
                retest_chk
        fi
 	echo "File gerenated correctly for iom a"
	echo "*** Generanting file devices from iom b"
	# > $devices_iomb	
	if [ $? != 0 ];then
                echo "Command for generate file devices from iom b fail "
                echo -e "\nFAIL" | tee -a $output
                retest_chk
        fi
	echo "File gerenated correctly for iom b"
	devices_iom_a=$(cat $devices_ioma | grep /dev/sd  | head -102 | awk '{print$2}')
	devices_iom_b=$(cat $devices_iomb | grep /dev/sd  | head -102 | awk '{print$2}')
	devices=(${devices_iom_a[@]} ${devices_iom_b[@]})
	if [ ${#devices[@]} -eq 204 ];then
		echo "Quantity HDDs :  ${#devices[@]} " | tee -a $output
	else 
		echo "Quantity HDDs WRONG " | tee -a $output
		echo -e "\nFAIL" | tee -a $output
		retest_chk
	fi
fi 

for disk in "${devices[@]}"; 
do
	sn=""
	pn=""
	fw=""
	disk_fn=`echo ${disk} | sed s'/\/dev\///g'`
	disk_files+=($disk_fn)
	if [[ $disk =~ nvme ]]; then
		sn=$(cat /sys/block/$disk_fn/device/serial)
		pn=$(cat /sys/block/$disk_fn/device/model)
		fw=$(cat /sys/block/$disk_fn/device/firmware_rev)
	elif [[ $disk =~ sd ]]; then
		sn=`smartctl -i $disk |grep  -i "Serial Number:" | awk -F: '{print $2}' | sed -e 's/[[:space:]]//g'`
		pn=`smartctl -i $disk |grep  -iE "Product:|Device Model:" | awk -F: '{print $2}' | sed -e 's/^[ \t]*//' |sed -e 's/[ \t]*$//'`
		fw=`smartctl -i $disk |grep -iE "Revision:|Firmware Version:" | awk -F: '{print $2}' | sed -e 's/[[:space:]]//g'`
		if [[ $iom -eq 1 ]] || [[ $iom == "a" ]];then 
			slot=`cat $devices_ioma | grep -w $disk | awk '{print$1" IOM A "}'`
		elif [[ $iom -eq 2 ]] || [[ $iom == "b" ]]; then  
			slot=`cat $devices_iomb | grep -w $disk | awk '{print$1" IOM B "}'`
		else
			if [ $cnt -gt 102 ];then 
				slot=`cat $devices_iomb | grep -w $disk | awk '{print$1" IOM B "}'`
			else
				slot=`cat $devices_ioma | grep -w $disk | awk '{print$1" IOM A "}'`
			fi
		fi
	
	else
		echo "Don't know what to do with device $disk" | tee -a $output
		retest_chk
	fi
	echo -e "\nStarting fio on disk $cnt, $disk" | tee -a $output		
	data_hdd="SN: $sn\nPN: $pn\nFW: $fw\nSlot: $slot"
	echo -e "$data_hdd" | tee /tmp/${disk_fn}  | tee -a $output
	fio_command="fio --filename=$disk --bs=$block_size --name=$name --ramp_time=1 --direct=1 --ioengine=libaio --iodepth=32 --time_based=1 --runtime=$time --readwrite=$io_type --rwmixread=75 --size=$size "
	echo -e "fio command : $fio_command"  | tee -a $output
	$fio_command >> /tmp/${disk_fn} 2>&1 &
	if [[ $cnt -eq ${#devices[@]} ]]; then		
		ps_cnt=`ps -aux | grep -E "fio --filename=/" | grep -v grep | awk '{print$2}' | wc -l `
		echo -e "-------------------------------------------- " | tee -a $output
		echo -e " Drives under FIO Test Please Wait" | tee -a $output
		echo -e "-------------------------------------------- " | tee -a $output
		while [ $ps_cnt -gt 0 ] 
		do
			ps_cnt=`ps -aux | grep -E "fio --filename=/" | grep -v grep | awk '{print$2}' | wc -l `			
			for disk_fn in "${disk_files[@]}";
			do
        			io_err=0
        			io_err=$(grep -c "error" /tmp/${disk_fn})
        			if [[ $io_err -ne 0 ]]; then
                			error=1
					ps_cnt=0					
			                echo -e "\nError: Disk $disk_fn had errors during testing"
					echo -e "\nKilling any existing fio processes\n" | tee -a $output
					fio_ps=$(ps -aux | grep -E "fio --filename=/" | grep -v grep | awk '{print$2}' )
					for job in "${fio_ps[@]}"
					do 
						kill -9 $job
					done
					break 
        			fi  
			done
		done
	fi 
	let cnt++
done

for disk_fn in "${disk_files[@]}";
do
	io_err=0

	io_err=$(grep -c "error" /tmp/${disk_fn})
	if [[ $io_err -ne 0 ]]; then
		error=1
		message="${message}\nError: Disk $disk_fn had errors during testing"
	fi

	for type in ${xtype[$io_type]}
	do
		read_io=0
		write_io=0
		echo -e "type $type"
		io=$(grep "$type" /tmp/${disk_fn} | awk -F',' '{print $1}' | awk -F'=' '{print $NF}' | sed -E 's/(B|KB|^C|GB|TB|MiB)//' | awk '{print$1}' | sed 's/s//g' | sed 's/\///g')
		echo -e "tested $io"		
		io=$(printf  %.0f "$io")			
		case "$type" in
                	"READ")
				read_io[$disk_fn]=$io
				if [[ $io -gt $high_read ]]; then
					high_read=$io
				fi
				if [[ $low_read -eq 0 ]]; then
					low_read=$io
				elif [[ $io -lt $low_read ]]; then
					low_read=$io
				fi
				let read_avg+=$io
				let read_cnt++
                       	;;
                	"WRITE")
				write_io[$disk_fn]=$io
				if [[ $io -gt $high_write ]]; then
					high_write=$io
				fi
				if [[ $low_write -eq 0 ]]; then
					low_write=$io
				elif [[ $io -lt $low_write ]]; then
					low_write=$io
				fi
				let write_avg+=$io
				let write_cnt++
                       	;;

			-*)
				echo -e "\nCould not determine IO to process" | tee -a $output
							retest_chk
			;;
		esac

	done
	echo -e "\n\nTest Log for Disk $disk_fn\n===========================" | tee -a $output
	cat /tmp/${disk_fn} | tee -a  $output
done

if [ $verify ]; then
	check_io
fi

echo -e $message | tee -a $output


echo "" | tee -a $output
date | tee -a $output
cnt=$cnt-1
echo -e "\nDrives tested: $cnt\n" | tee -a $output

if [[ $error -eq 1 ]]; then
	echo -e "\nFAIL" | tee -a $output
	retest_chk
else		
	#STATUS PASS
	echo -e "\nFinished" | tee -a $output
	date | tee -a $output
	echo -e "\nPASS" | tee -a $output
	pass
fi

}
echo -e "Started" | tee -a $output

FioTest
