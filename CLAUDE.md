# use gcloud

1. Use the following scripts and files, these are tested and working, do not modify them:
- "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\deploy_UbMV_Doker28_Traefik.ps1"
- "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\destroy_UbMV_Doker28_Traefik.ps1" 
- "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\.env"
- "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\.env.example"
- "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\.gitignore"
- "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\docker-compose.yml"

2. Add to docker-compose.yml the configurations to create the services mongodb, postgres, rustfs, mailhog and redis. Rustfs will have two http websecure services at ports 9000 (rustfs-api.deviaaps.com) and port 9001 (rustfs-console.deviaaps.com), use websecure for Rustfs and Mailhog, the certificate resolver for Rustfs and Mailhog is Cloudflare. The Rustfs image is docker pull rustfs/rustfs:latest-glibc. The websecure service for MailHog is mailhog.deviaaps.com for port 8025.
MongoDB, Postgres and redis will not be in Traefik, publish the ports for MongoDB, Postgres and redis. Use mongo:7.0. All services will be in the miseia-net external network. Use .env for environment variables and use placeholders for sensitive data.

3. Create a new file at the root project directory named deploy_UbMV_Doker28_Traefik_infra.ps1, where you should copy the logic from "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\deploy_UbMV_Doker28_Traefik.ps1" and append all instructions to automate and run the docker compose to install traefik and the requested services.

3. Create a corresponding destroy_UbMV_Doker28_Traefik_infra.ps1, based on "D:\Master-IA-Dev\00-GoogleCloud\003_Traefik_in_VM\destroy_UbMV_Doker28_Traefik.ps1", make sure the new script removes all resources related to the virtual machine, docker, traefik and the services configs.

4. Run the deploy_UbMV_Doker28_Traefik_infra.ps1, and before testing, prompt the user to "Update Cloudflare DNS entry and the token IP to reflect the new VPS network IP access", show the ssh command to access the virtual machine.

5. Once the user complies, test traefik and all services readiness.

6. Give me ssh command to access the ubuntu machine and detailed shell instructions to validate docker, traefik and all the services manually, 

7. Additionally create a deploy_standalone_infra_docker_compose.yml file that should contain the docker compose config ONLY FOR the services mongodb, postgres, rustfs, mailhog and redis. Provide detailed step by step instructions to run the docker compose as an standalone separate process for a use case where the virtual machine, docker and traefik were already installed.
